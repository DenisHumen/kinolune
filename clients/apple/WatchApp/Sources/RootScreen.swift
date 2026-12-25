// SPDX-License-Identifier: MPL-2.0
// EXT-005: the pages, the screen of a start over them, and the questions to
// the iPhone while the app is in front.
import SwiftUI
import WatchKit
import WatchRemoteKit

struct RootScreen: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var remote: WatchRemote
    @EnvironmentObject private var router: Router
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $router.path) {
            LibraryScreen()
                .navigationDestination(for: Route.self) { page($0) }
        }
        .fullScreenCover(isPresented: Binding(
            get: { library.start != .idle },
            set: { if !$0 { library.closeStart() } }
        )) {
            StartScreen()
        }
        .task(id: scenePhase) {
            // In front only: the iPhone sleeps when nobody looks.
            guard scenePhase == .active else {
                if scenePhase == .background { router.appeared() }
                return
            }
            await ask()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(WatchRemote.refreshEvery))
                guard !Task.isCancelled else { return }
                await ask()
                // Kinolune was opened on the iPhone meanwhile: no button for
                // that. A lock and a way back it reports by itself.
                if library.phase == .trouble(.openPhone) { await library.refreshHome() }
            }
        }
        // Beside the remote: a slow library does not hold it.
        .task(id: scenePhase) {
            if scenePhase == .active { await library.refreshHome() }
        }
        .onChange(of: remote.screen) { _, screen in router.look(at: screen) }
        .onChange(of: library.start) { _, start in turned(start) }
        .onChange(of: library.epoch) {
            ArtMemory.wipe()
            router.wiped()
        }
        .onChange(of: router.path.isEmpty) { _, home in
            // A film was watched meanwhile, or a title is gone.
            if home { Task { await library.refreshHome() } }
        }
    }

    private func ask() async {
        let sure = await remote.refresh()
        // Away meanwhile: the next time in front asks again.
        guard !Task.isCancelled else { return }
        router.look(at: remote.screen, sure: sure)
    }

    @ViewBuilder
    private func page(_ route: Route) -> some View {
        switch route {
        case let .list(list): PosterGrid(list: list)
        case let .title(card): TitleScreen(card: card, library: library).id(card)
        case let .episodes(model): EpisodesScreen(model: model)
        case let .seasons(model): SeasonsScreen(model: model)
        case let .devices(model): DevicesScreen(model: model)
        case let .search(text): SearchScreen(text: text)
        case .remote: RemoteScreen()
        case .remoteDevices: RemoteDevicesScreen()
        }
    }

    private func turned(_ start: WatchStart) {
        switch start {
        case .idle, .turningOn:
            break
        case .started:
            WKInterfaceDevice.current().play(.success)
            // Without a player yet the page of the title is the honest place.
            if remote.player != nil { router.openRemote() }
            library.closeStart()
        case .trouble(.locked):
            library.closeStart() // The library behind it says the same.
        case .refused, .trouble:
            WKInterfaceDevice.current().play(.failure)
        }
    }
}
