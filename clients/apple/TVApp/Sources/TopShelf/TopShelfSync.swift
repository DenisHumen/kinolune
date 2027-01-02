// SPDX-License-Identifier: MPL-2.0
// TV-010 (ADR-NNNN): keeps the Top Shelf in step with the app and opens its
// links. The snapshot is written again when Home, the profile or App Lock
// change and when the app goes to the background (the player has just saved
// its place). A link waits until the library is open and nobody is asked
// for a PIN or a profile, and opens only what the active profile sees.
// EXT-005: a title another device asks for goes the same way, but never
// waits for a PIN and closes nothing before it is known to open.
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

    /// Who wants [pending].
    private enum Asker: Equatable {
        case link
        /// From the place where another device is (EXT-002).
        case take(positionMs: UInt64)
        /// From the saved place (EXT-005).
        case open
    }

    private var asker = Asker.link
    /// ``RemoteLink/turn`` of [pending]: another one means that something
    /// newer was asked for or that nobody waits any more.
    private var turn = 0
    private let remote: RemoteLink

    let publisher: TopShelfPublisher
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    init(publisher: TopShelfPublisher = TopShelfPublisher(), remote: RemoteLink? = nil) {
        self.publisher = publisher
        self.remote = remote ?? .shared
    }

    func received(_ url: URL) {
        guard let link = TopShelfLink(url) else { return }
        remote.newer()
        wait(for: link, asker: .link)
    }

    /// EXT-002: the watch asks to play here what another device plays.
    func take(itemID: String, positionMs: UInt64) {
        wait(for: .play(itemID), asker: .take(positionMs: positionMs))
    }

    /// EXT-005: another device asks for this title.
    func open(itemID: String) {
        wait(for: .play(itemID), asker: .open)
    }

    /// TV-024: from the menu of a title, once the menu is gone.
    func play(itemID: String, startAt: UInt64?) {
        Task {
            guard await Self.presentedScreenClosed(tries: 30) else { return }
            playing = Play(itemID: itemID, startAt: startAt)
        }
    }

    private func wait(for link: TopShelfLink, asker: Asker) {
        self.asker = asker
        turn = remote.turn
        pending = link
    }

    /// App Lock, a PIN or the picker covers the app: nothing plays on, and
    /// who waits for a title hears why.
    func covered() {
        playing = nil
        remote.covered()
    }

    /// Why a title that another device asked for cannot open now; the order
    /// of docs/design/watch/contract.md §4.
    static func closed(ready: Bool, gate: ProfileModel.Gate?, background: Bool) -> String? {
        if !ready { return "not_ready" }
        if case .picker = gate { return "picker" }
        if background { return "background" }
        return gate == nil ? nil : "locked"
    }

    /// Opens the waiting link once `ready` (the library is open, no gate).
    /// `closeOthers`: full screens that do not belong to a page.
    func openPending(
        ready: () -> Bool, browse: BrowseModel, router: AppRouter, closeOthers: () -> Void = {}
    ) async {
        guard let link = pending else { return }
        guard turn == remote.turn else {
            pending = nil
            return
        }
        // Another link may come in during the waits below.
        let who = asker
        let mine = turn
        let id = switch link {
        case let .item(id), let .play(id): id
        }
        /// Who asked hears it; false: go on.
        func blocked() -> Bool {
            let why = who == .open ? remote.gate?() : nil
            guard why != nil || !ready() else { return false }
            if who == .open { remote.failed(itemID: id, why: why ?? "not_ready") }
            return true
        }
        guard !blocked() else {
            // A link waits for the PIN; another device does not.
            if who == .open { pending = nil }
            return
        }
        pending = nil
        // The cards are of the user's library, never of the demo (PKG-013).
        await browse.leaveDemo()
        let item = await browse.item(id: id)
        // A gate may have come up, or another link in: those win.
        guard mine == remote.turn else { return }
        guard !blocked() else {
            if who != .open { pending = link }
            return
        }
        // For another device nothing closes before the title is known to open.
        switch who {
        case .link: break
        case .take:
            guard item != nil, browse.playback != nil else { return remote.takeFailed() }
        case .open:
            guard item != nil else { return remote.failed(itemID: id, why: "not_found") }
            guard let library = browse.playback else { return remote.failed(itemID: id, why: "not_ready") }
            let why = await PlayerModel.refusal(of: id, in: library)
            guard mine == remote.turn, !blocked() else { return }
            if let why { return remote.failed(itemID: id, why: why) }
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
            closeOthers()
            let free = await Self.presentedScreenClosed(tries: who == .open ? 20 : 30)
            guard mine == remote.turn else { return }
            guard !blocked() else {
                if case .take = who { remote.takeFailed() }
                return
            }
            // A second player over the first one would not show.
            if who == .open, !free { return remote.failed(itemID: id, why: "failed") }
            let startAt: UInt64? = if case let .take(positionMs) = who { positionMs } else { nil }
            playing = Play(itemID: item.id, startAt: startAt)
        }
    }

    /// A screen cannot be presented while another one is closing. False:
    /// it is still there after `tries` tenths of a second.
    private static func presentedScreenClosed(tries: Int) async -> Bool {
        func busy() -> Bool {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
                .contains { $0.presentedViewController != nil }
        }
        for _ in 0 ..< tries where busy() { try? await Task.sleep(for: .milliseconds(100)) }
        return !busy()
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
    @EnvironmentObject private var music: MusicPlayer
    @EnvironmentObject private var twitch: TwitchModel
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
                if gate != nil { model.covered() }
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
                // EXT-005: a title for another device.
                RemoteLink.shared.gate = { [browse, profiles] in
                    TopShelfModel.closed(
                        ready: browse.phase == .ready && browse.playback != nil && profiles.started,
                        gate: profiles.gate, background: UIApplication.shared.applicationState == .background
                    )
                }
                RemoteLink.shared.openTitle = { [model] item, _ in model.open(itemID: item) }
            }
            .onChange(of: LinkInput(pending: model.pending, ready: ready), initial: true) { _, _ in
                Task {
                    await model.openPending(ready: { ready }, browse: browse, router: router) {
                        // Over the tabs, not on a page: `resetAll` leaves them.
                        music.showsNowPlaying = false
                        twitch.playing = nil
                    }
                }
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
