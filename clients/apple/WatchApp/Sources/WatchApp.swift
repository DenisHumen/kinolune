// SPDX-License-Identifier: MPL-2.0
// EXT-005: Kinolune on an Apple Watch: the library of the iPhone and the
// remote of what plays (EXT-002), also on the watch face (EXT-003).
import SwiftUI
import UserNotifications
import WatchRemoteKit
import WidgetKit

@main
struct KinoluneWatchApp: App {
    @StateObject private var library: WatchLibrary
    @StateObject private var remote: WatchRemote
    @StateObject private var router: Router
    private let link: PhoneLink
    /// The system does not keep its delegate.
    private let taps: NoticeTaps

    init() {
        let (link, library, remote, router) = Self.make()
        self.link = link
        let taps = NoticeTaps(router: router)
        self.taps = taps
        UNUserNotificationCenter.current().delegate = taps
        _library = StateObject(wrappedValue: library)
        _remote = StateObject(wrappedValue: remote)
        _router = StateObject(wrappedValue: router)
    }

    @MainActor
    private static func make() -> (PhoneLink, WatchLibrary, WatchRemote, Router) {
        #if DEBUG
        if let fixture = Fixture.current {
            let link = FixtureLink(fixture)
            let remote = WatchRemote(link: link)
            let library = WatchLibrary(link: link, remote: remote, cache: WatchCache(directory: Fixture.directory))
            library.activated(nil)
            return (link, library, remote, Router(opensRemote: fixture == .playing))
        }
        #endif
        let link = WatchLink()
        let remote = WatchRemote(link: link)
        let library = WatchLibrary(link: link, remote: remote, cache: WatchCache(), face: face())
        link.library = library
        link.activate()
        return (link, library, remote, Router())
    }

    @MainActor
    private static func face() -> WatchNowStore? {
        WatchNowStore.shared.map { directory in
            WatchNowStore(directory: directory) {
                WidgetCenter.shared.reloadTimelines(ofKind: WatchNowStore.kind)
            }
        }
    }

    var body: some Scene {
        let watch = link as? WatchLink
        return WindowGroup {
            RootScreen()
                .environmentObject(library)
                .environmentObject(remote)
                .environmentObject(router)
                .onOpenURL { router.open($0) }
                #if DEBUG
                .task { await Fixture.current?.open(router, library, remote) }
                #endif
        }
        .backgroundTask(.watchConnectivity) { await watch?.drained() }
    }
}
