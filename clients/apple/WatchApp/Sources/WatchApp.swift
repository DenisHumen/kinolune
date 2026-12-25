// SPDX-License-Identifier: MPL-2.0
// EXT-002: the remote on an Apple Watch.
import SwiftUI
import WatchRemoteKit

@main
struct KinoluneWatchApp: App {
    @StateObject private var remote: WatchRemote
    private let link: PhoneLink
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let (link, remote) = Self.make()
        self.link = link
        _remote = StateObject(wrappedValue: remote)
    }

    @MainActor
    private static func make() -> (PhoneLink, WatchRemote) {
        #if DEBUG
        if let fixture = FixtureLink(UserDefaults.standard.string(forKey: "WatchFixture")) {
            return (fixture, WatchRemote(link: fixture))
        }
        #endif
        let link = WatchLink()
        let remote = WatchRemote(link: link)
        link.remote = remote
        link.activate()
        return (link, remote)
    }

    var body: some Scene {
        WindowGroup {
            RemoteScreen(remote: remote)
                .task(id: scenePhase) {
                    // In front only: the iPhone sleeps when nobody looks.
                    while scenePhase == .active, !Task.isCancelled {
                        await remote.refresh()
                        try? await Task.sleep(for: .seconds(WatchRemote.refreshEvery))
                    }
                }
        }
    }
}
