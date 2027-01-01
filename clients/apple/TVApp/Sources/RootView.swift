// SPDX-License-Identifier: MPL-2.0
// TV-001, TV-006: top tab bar (tvOS style) with one screen per section,
// each in its own NavigationStack (AppRouter). Navigation is the system
// focus engine: swipe left/right in the tab bar, down into the content,
// Menu/Back pops the section's stack and then returns to the tab bar.
// TV-007: Home, Movies and TV Shows read the core's library (BrowseModel).
// UI-065: interface sounds (UISounds) on focus moves, Select, tabs, Back.
// TV-011: the profile picker and App Lock cover the app (ProfileGateView);
// another profile reloads the library; leaving Settings or the app locks
// Settings of a supervised profile again.
// TV-013: the music player lives here, above the screens: it plays on while
// the user browses, Play/Pause works everywhere, a video pauses it.
import SwiftUI

struct RootView: View {
    @StateObject private var router = AppRouter()
    @StateObject private var library = LibraryModel()
    @StateObject private var browse = BrowseModel()
    @StateObject private var profiles = ProfileModel()
    @StateObject private var topShelf = TopShelfModel()
    @StateObject private var music = MusicModel()
    @StateObject private var musicPlayer = MusicPlayer()
    @StateObject private var twitch = TwitchModel()
    @StateObject private var setup = SetupModel()
    @StateObject private var notices = NoticeFeeds()
    @StateObject private var plus = PlusScope.Models()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            // The tabs are not built under the gate: a disabled TabView keeps
            // the focus and the gate's keys never get it (tvOS 27).
            if let gate = profiles.gate {
                ProfileGateView(gate: gate)
                    .transition(.opacity)
            } else {
                tabs.topShelfPlayer(topShelf, browse: browse)
                    .musicPlayer(musicPlayer)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: profiles.gate)
        // TV-010: the Top Shelf of the home screen and its links.
        .modifier(TopShelfSync(model: topShelf, browse: browse, profiles: profiles, router: router))
        // DSN-030: the v2 ambient light under every screen.
        .background(AmbientBackground())
        // UI-065: soft interface sounds (focus, Select, tabs, Back).
        .background(SelectPressSound().allowsHitTesting(false))
        .onAppear { UISounds.shared.observeFocus() }
        .environmentObject(router)
        .environmentObject(library)
        .environmentObject(browse)
        .modifier(ViewSettingsScope(settings: browse.settings))
        .environmentObject(profiles)
        .environmentObject(music)
        .environmentObject(musicPlayer)
        .environmentObject(twitch)
        .environmentObject(setup)
        // TV-008: the family's sync and scans on this TV.
        .task(id: browse.phase) {
            guard browse.phase == .ready else { return }
            setup.onLibraryChanged = { [browse, music, profiles, away = plus.away] in
                // SUB-053: an own server may have come with it.
                Task { await away.sourcesChanged() }
                await browse.load()
                await music.reload()
                await profiles.refresh()
            }
            await setup.open(browse.library)
            // SUB-053: beside the cloud: each may wait for the network long.
            Task { await plus.away.open(setup.service) }
            await plus.cloud.open(setup.service)
        }
        // SYNC-023: the Kinolune+ account and the sync through the cloud.
        .modifier(PlusScope(models: plus, account: plus.account, setup: setup))
        // TV-014: banners about what happens while the app is open.
        .modifier(NoticeSources(feeds: notices, browse: browse, profiles: profiles, twitch: twitch, setup: setup))
        // SUB-047: a gift of Kinolune+ ends.
        .modifier(FreeEndTold(
            feeds: notices, account: plus.account, profiles: profiles, router: router, topShelf: topShelf
        ))
        .environment(\.videoStarted) { [musicPlayer] in musicPlayer.videoStarted() }
        // TV-013: the music of the open library, read again with it.
        .task(id: browse.phase) {
            if case let .failed(text) = browse.phase { music.unavailable(text) }
            guard browse.phase == .ready, music.library == nil else { return }
            musicPlayer.use(browse.music)
            await music.load(browse.music)
        }
        // BUG-090: the image cache is restored from the library the screens
        // show, once it is open.
        .task(id: browse.phase) { await library.start(library: browse.library, phase: browse.phase) }
        .task {
            // BUG-261: a page opened by a link is not left under a player.
            router.onReset = { [musicPlayer, twitch] in
                musicPlayer.showsNowPlaying = false
                twitch.playing = nil
            }
            // Here, not with the first music: a profile picked before the
            // first lists are read loads the music itself.
            musicPlayer.onPlayRecorded = { [music] in Task { await music.reload() } }
            profiles.onProfileChanged = { [browse, router, music, musicPlayer, twitch, notices] in
                // The gate is still up: the tabs come back with the lists of
                // this profile (BUG-261).
                browse.clear()
                music.clear()
                router.resetAll()
                notices.reset()
                twitch.profileChanged()
                musicPlayer.use(browse.music)
                await browse.load()
                Task { await music.load(browse.music) }
            }
            // App Lock and the picker come before the first lists, also when
            // the library opens only at a later try (BUG-261).
            profiles.follow(browse)
            await browse.load()
        }
        .onChange(of: router.selection) { old, _ in
            if old == .settings { lockSettings { profiles.lockSettings() } }
        }
        .onChange(of: scenePhase) { old, phase in
            if phase == .background { lockSettings { profiles.enteredBackground() } }
            // BUG-100: back in the app, the rows and counts are read again
            // (files may have come and gone meanwhile).
            if phase == .background {
                setup.background()
                // LIB-030: the log goes into the file, in background time
                // and off the main thread; tvOS may end the app in the
                // background without a word.
                if let library = browse.library { BackgroundCheckpoint.start { library.checkpoint() } }
            }
            if phase == .active, old == .background {
                Task {
                    await setup.foreground()
                    await browse.load()
                    await music.reload()
                }
            }
        }
    }

    /// Locks Settings again and, when they are locked, drops the pages
    /// opened from them (Status): coming back shows the parent-PIN pad, not
    /// a page a parent had opened.
    private func lockSettings(_ lock: () -> Void) {
        lock()
        if profiles.settingsLocked { router.popToRoot(in: .settings) }
    }

    private var tabs: some View {
        TabView(selection: $router.selection) {
            ForEach(AppTab.allCases) { tab in
                NavigationStack(path: router.path(for: tab)) {
                    screen(for: tab)
                        .navigationDestination(for: AppRoute.self) { RouteView(route: $0) }
                }
                .tabItem { Text(tab.title) }
                .tag(tab)
            }
        }
    }

    @ViewBuilder
    private func screen(for tab: AppTab) -> some View {
        switch tab {
        case .home: HomeView()
        case .movies, .tvShows: LibraryGridView(tab: tab)
        case .twitch: TwitchView()
        case .music: MusicView()
        case .search: SearchView()
        case .settings: SettingsView()
        }
    }
}

#Preview {
    RootView()
}
