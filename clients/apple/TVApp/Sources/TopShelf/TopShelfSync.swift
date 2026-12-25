// SPDX-License-Identifier: MPL-2.0
// TV-010 (ADR-NNNN): keeps the Top Shelf in step with the app and opens its
// links. The snapshot is written again when Home, the profile or App Lock
// change and when the app goes to the background (the player has just saved
// its place). A link waits until the library is open and nobody is asked
// for a PIN or a profile, and opens only what the active profile sees.
import SwiftUI
import UIKit

@MainActor
final class TopShelfModel: ObservableObject {
    /// An item started from the Top Shelf.
    struct Play: Identifiable, Equatable {
        var itemID: String
        /// Where another device of the family is in it (EXT-002).
        var startAt: UInt64?
        let id = UUID()
    }

    @Published var playing: Play?
    /// A link that waits for the library, the picker or a PIN.
    @Published private(set) var pending: TopShelfLink?
    /// The place for [pending] when another device gave it.
    private var startAt: UInt64?

    let publisher: TopShelfPublisher
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    init(publisher: TopShelfPublisher = TopShelfPublisher()) {
        self.publisher = publisher
    }

    func received(_ url: URL) {
        guard let link = TopShelfLink(url) else { return }
        startAt = nil
        pending = link
    }

    /// EXT-002: the watch asks to play here what another device plays.
    func take(itemID: String, positionMs: UInt64) {
        startAt = positionMs
        pending = .play(itemID)
    }

    /// Opens the waiting link once `ready` (the library is open, no gate).
    func openPending(ready: () -> Bool, browse: BrowseModel, router: AppRouter) async {
        guard ready(), let link = pending else { return }
        pending = nil
        // Another link may come in during the waits below.
        let startAt = startAt
        // The cards are of the user's library, never of the demo.
        await browse.leaveDemo()
        let id = switch link {
        case let .item(id), let .play(id): id
        }
        let item = await browse.item(id: id)
        // A gate may have come up, or another link in: those win.
        guard ready(), pending == nil else {
            if pending == nil { pending = link }
            return
        }
        // Every tab to its root: this also closes a page with its player.
        playing = nil
        router.resetAll()
        guard let item else { return }
        switch link {
        case .item:
            router.open(.item(id: item.id), in: .home)
        case .play:
            guard browse.playback != nil else { return }
            await Self.presentedScreenClosed()
            guard ready() else { return }
            playing = Play(itemID: item.id, startAt: startAt)
        }
    }

    /// A screen cannot be presented while another one is closing.
    private static func presentedScreenClosed() async {
        func busy() -> Bool {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
                .contains { $0.presentedViewController != nil }
        }
        for _ in 0 ..< 30 where busy() { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// The last write of this visit, allowed to finish in the background.
    func publishBeforeSuspension(_ publish: @escaping @MainActor () async -> Void) {
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "top-shelf") { [weak self] in
            self?.endBackgroundTask()
        }
        Task {
            // The player saves its place off the main actor.
            try? await Task.sleep(for: .milliseconds(700))
            await publish()
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

/// On the root view: publishing and links.
struct TopShelfSync: ViewModifier {
    @ObservedObject var model: TopShelfModel
    @ObservedObject var browse: BrowseModel
    @ObservedObject var profiles: ProfileModel
    @ObservedObject var router: AppRouter
    @Environment(\.scenePhase) private var scenePhase

    /// What the snapshot depends on.
    private struct Input: Equatable {
        var phase: BrowseModel.Phase
        var home: HomeContent
        var started: Bool
        var profile: TVProfile?
        var appLock: Bool
    }

    private var input: Input {
        Input(phase: browse.phase, home: browse.home, started: profiles.started,
              profile: profiles.active, appLock: profiles.appLockActive)
    }

    private struct LinkInput: Equatable {
        var pending: TopShelfLink?
        var ready: Bool
    }

    private var ready: Bool { browse.phase == .ready && profiles.started && profiles.gate == nil }

    func body(content: Content) -> some View {
        content
            .onChange(of: input, initial: true) { old, new in
                // Off the home screen at once, before anything slower.
                let other = old.started && old.profile?.id != new.profile?.id
                if new.started, other || !TopShelfPublisher.mayShow(new.profile, appLock: new.appLock) {
                    model.publisher.withdraw()
                }
                if case .failed = new.phase { model.publisher.withdraw() }
                Task { await publish() }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                // The system gives little time: with the posters at hand,
                // unless the user is back already.
                case .background: model.publishBeforeSuspension {
                        await publish(download: UIApplication.shared.applicationState != .background)
                    }
                // And those that were missing then.
                case .active: Task { await publish() }
                default: break
                }
            }
            .onChange(of: profiles.gate) { _, gate in
                // App Lock or the picker covers the app: nothing plays on.
                if gate != nil { model.playing = nil }
            }
            .onOpenURL { model.received($0) }
            // EXT-002: under App Lock, a PIN or the picker the answer is «no».
            .task {
                RemoteLink.shared.open = { [model, browse, profiles] item, positionMs in
                    guard browse.phase == .ready, browse.playback != nil,
                          profiles.started, profiles.gate == nil
                    else { return false }
                    model.take(itemID: item, positionMs: positionMs)
                    return true
                }
            }
            .onChange(of: LinkInput(pending: model.pending, ready: ready), initial: true) { _, _ in
                Task { await model.openPending(ready: { ready }, browse: browse, router: router) }
            }
    }

    private func publish(download: Bool = true) async {
        guard browse.phase == .ready, profiles.started, let library = browse.library else { return }
        await model.publisher.publish(library: library, appLock: profiles.appLockActive, download: download)
    }
}

extension View {
    /// On the tabs, under the gate: the player opened from the Top Shelf.
    /// Back from it, Home shows the new place.
    func topShelfPlayer(_ model: TopShelfModel, browse: BrowseModel) -> some View {
        fullScreenCover(
            item: Binding(get: { model.playing }, set: { model.playing = $0 }),
            onDismiss: { Task { await browse.load() } },
            content: { play in
                if let library = browse.playback { PlayerView(itemID: play.itemID, startAt: play.startAt, library: library) }
            }
        )
    }
}
