// SPDX-License-Identifier: MPL-2.0
// EXT-005: where the person is in the app. The library is the root; the
// remote opens by itself when something plays.
import SwiftUI
import WatchRemoteKit

enum Route: Hashable {
    case list(WatchList)
    case title(WatchCard)
    case episodes(TitleModel), seasons(TitleModel), devices(TitleModel)
    case search(String)
    case remote, remoteDevices
}

@MainActor
final class Router: ObservableObject {
    @Published var path: [Route] = []
    /// The page whose film is being turned on.
    @Published private(set) var starting: TitleModel?
    /// What was asked for last, for one more try.
    private var asked: (card: WatchCard, device: WatchDevice)?
    /// Grows when a title is gone: the lists under it read again.
    @Published private(set) var rereads = 0

    /// Once for each time the app comes to the front.
    private var opensRemote: Bool

    init(opensRemote: Bool = true) { self.opensRemote = opensRemote }

    // MARK: The remote

    /// The app was away and is in front again.
    func appeared() { opensRemote = true }

    /// Something plays: its remote is what the wrist was raised for. Not
    /// when the person is already choosing something. `sure`: the iPhone has
    /// just said so. The state it left earlier may say «nothing plays» about
    /// a film that began since: that does not count yet.
    func look(at screen: WatchRemote.Screen, sure: Bool = false) {
        guard opensRemote else { return }
        guard path.isEmpty else {
            opensRemote = false
            return
        }
        switch screen {
        case .playing:
            opensRemote = false
            path = [.remote]
        case .idle:
            if sure { opensRemote = false }
        case .connecting, .phoneAway:
            break
        }
    }

    func openRemote() {
        if !path.contains(.remote) { path.append(.remote) }
    }

    func closeRemote() {
        if let i = path.firstIndex(of: .remote) { path.removeSubrange(i...) }
    }

    /// A tap on the widget (EXT-003): `kinolune://remote`.
    func open(_ url: URL) {
        if url.scheme == "kinolune", url.host() == "remote" { openRemote() }
    }

    // MARK: Pages

    /// The title of a notification that was tapped (EXT-003).
    func open(_ card: WatchCard) {
        guard path.last != .title(card) else { return }
        path = [.title(card)]
    }

    func back() {
        if !path.isEmpty { path.removeLast() }
    }

    /// The iPhone does not have `route` any more.
    func gone(_ route: Route) {
        guard let i = path.firstIndex(of: route) else { return }
        path.removeSubrange(i...)
        rereads += 1
    }

    /// Another profile or a lock. The remote stays: it shows what plays, not
    /// the library.
    func wiped() {
        path = path.contains(.remote) ? [.remote] : []
        starting = nil
        asked = nil
    }

    // MARK: Start

    /// Turns `card` on where `model` says; without a device its list opens
    /// and says why.
    func play(_ card: WatchCard, from model: TitleModel) {
        let page = path.last
        Task {
            let ready = await model.readyDevice()
            // Gone to another page meanwhile: no film nobody waits for.
            guard path.last == page else { return }
            guard let device = ready else {
                path.append(.devices(model))
                return
            }
            starting = model
            asked = (card, device)
            await model.library.play(card, on: device)
        }
    }

    func playAgain() {
        guard let starting, let asked else { return }
        Task { await starting.library.play(asked.card, on: asked.device) }
    }

    func otherDevice() {
        if let starting, path.last != .devices(starting) { path.append(.devices(starting)) }
    }
}
