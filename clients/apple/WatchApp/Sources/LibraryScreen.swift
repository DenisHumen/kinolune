// SPDX-License-Identifier: MPL-2.0
// EXT-005: the first screen: what was not finished, then four sections.
import SwiftUI
import WatchKit
import WatchRemoteKit

struct LibraryScreen: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var remote: WatchRemote
    @EnvironmentObject private var router: Router
    /// Stays while the iPhone is asked again without a tap: else the line
    /// would blink every ten seconds.
    @State private var trouble: WatchTrouble?

    var body: some View {
        Group {
            if library.home == nil, let trouble {
                VStack(spacing: 6) {
                    StateMessage(trouble) {
                        self.trouble = nil
                        Task {
                            await library.refreshHome()
                            // The same answer at once is no change to notice.
                            if case let .trouble(same) = library.phase { self.trouble = same }
                        }
                    }
                    // A lock hides the library, not the remote of the film.
                    if let player = remote.player {
                        NavigationLink(value: Route.remote) { Text(player.title) }
                            .buttonStyle(SoftButtonStyle())
                            .scenePadding(.horizontal)
                            .accessibilityLabel(Text("Playing now"))
                            .accessibilityValue(Text(player.title))
                    }
                }
            } else if let home = library.home {
                if home.sections.isEmpty, home.continuing.isEmpty, remote.player == nil {
                    StateMessage(icon: "film", text: Text("Add films in Kinolune on iPhone"), button: "Try again") {
                        Task { await library.refreshHome() }
                    }
                } else {
                    list(home)
                }
            } else {
                ProgressView()
            }
        }
        .onChange(of: library.phase, initial: true) { _, phase in
            switch phase {
            case let .trouble(new): trouble = new
            case .ready: trouble = nil
            case .connecting: break
            }
        }
        .toolbar {
            if case .ready = library.phase, library.home?.search == true {
                ToolbarItem(placement: .topBarLeading) {
                    SearchLink { Image(systemName: "magnifyingglass") } found: { router.path.append(.search($0)) }
                        .accessibilityLabel(Text("Search"))
                }
            }
        }
    }

    private func list(_ home: WatchHome) -> some View {
        List {
            if let player = remote.player {
                NavigationLink(value: Route.remote) { NowRow(player: player) }
            }
            ForEach(home.continuing) { card in
                NavigationLink(value: Route.title(card)) { Hero(card: card) }
                    .buttonStyle(CardButtonStyle())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            ForEach(home.sections, id: \.self) { section in
                NavigationLink(value: Route.list(section)) {
                    Label {
                        Text(section.name)
                    } icon: {
                        Image(systemName: section.icon).foregroundStyle(WatchPalette.current.muted)
                    }
                }
            }
        }
    }
}

/// Back to the remote after it was left.
private struct NowRow: View {
    let player: WatchPlayer

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(player.title).lineLimit(1)
                Text(player.name).font(.footnote).foregroundStyle(WatchPalette.current.muted).lineLimit(1)
            }
        } icon: {
            Image(systemName: player.playing ? "play.fill" : "pause.fill")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Playing now"))
        .accessibilityValue(Text(verbatim: "\(player.title), \(player.name)"))
    }
}

/// A large picture of an unfinished title. Backdrops have no lettering, so
/// the title is on it, as in the approved mockup; posters have none added.
private struct Hero: View {
    let card: WatchCard

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(card.title).font(.headline).lineLimit(2)
            Text(card.progressLine).font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
            if let percent = card.percent { Bar(value: Double(percent) / 100).padding(.top, 6) }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(WatchPalette.current.text)
        .padding(.horizontal, 14)
        .padding(.bottom, 13)
        .padding(.top, 30)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .bottomLeading)
        .background { Art(card, .wide).overlay { Shade() } }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// 148 points on a 46 mm watch; the next one shows under it on each size.
    @MainActor private static let height = WKInterfaceDevice.current().screenBounds.width * 0.71
}
