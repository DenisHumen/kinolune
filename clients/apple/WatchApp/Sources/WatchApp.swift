// SPDX-License-Identifier: MPL-2.0
// EXT-005: Kinolune on an Apple Watch: the library of the iPhone and the
// remote of what plays (EXT-002).
import SwiftUI
import WatchRemoteKit

@main
struct KinoluneWatchApp: App {
    @StateObject private var library: WatchLibrary
    @StateObject private var remote: WatchRemote
    @StateObject private var router: Router
    private let link: PhoneLink

    init() {
        let (link, library, remote, router) = Self.make()
        self.link = link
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
        let library = WatchLibrary(link: link, remote: remote, cache: WatchCache())
        link.library = library
        link.activate()
        return (link, library, remote, Router())
    }

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .environmentObject(library)
                .environmentObject(remote)
                .environmentObject(router)
                #if DEBUG
                .task { await Fixture.current?.open(router, library, remote) }
                #endif
        }
    }
}
