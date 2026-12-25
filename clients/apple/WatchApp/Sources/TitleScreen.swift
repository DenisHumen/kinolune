// SPDX-License-Identifier: MPL-2.0
// EXT-005: a title: its picture, one main button, where it will play.
import SwiftUI
import WatchRemoteKit

struct TitleScreen: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var router: Router
    @StateObject private var model: TitleModel

    init(card: WatchCard, library: WatchLibrary) {
        _model = StateObject(wrappedValue: TitleModel(card: card, library: library))
    }

    var body: some View {
        Group {
            if model.page == nil, let trouble = model.trouble {
                StateMessage(trouble) { model.open() }
            } else {
                // Large text scrolls; otherwise the buttons sit at the bottom.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
                .scenePadding(.horizontal)
                .padding(.bottom, 12)
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .containerBackground(for: .navigation) {
            // Drawn outside this view: it gets the library from here.
            Art(model.pictured, .wide, tile: .black)
                .overlay { Shade() }
                .ignoresSafeArea()
                .environmentObject(library)
        }
        // Again after the film: "24 min left" has changed.
        .onAppear { model.open() }
        .onChange(of: library.staleArt) { old, new in
            if let key = model.pictured.wide, new.subtracting(old).contains(key) { Task { await model.load() } }
        }
        .onChange(of: model.gone) { _, gone in
            if gone { router.gone(.title(model.card)) }
        }
    }

    private var card: WatchCard { model.page?.card ?? model.card }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            Group {
                Text(card.title).font(.title3.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                Text(card.pageLine(model.page?.play))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2)
                    .padding(.top, 2)
            }
            .accessibilityElement(children: .combine)
            // A show without episodes has nothing to turn on.
            if model.page == nil || model.page?.play != nil {
                watch.padding(.top, 10)
                HStack(spacing: 6) {
                    device
                    if model.page?.seasons.isEmpty == false { episodes }
                }
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var watch: some View {
        Button {
            if let play = model.page?.play { router.play(play, from: model) }
        } label: {
            if model.page == nil || model.waiting {
                ProgressView().tint(WatchPalette.current.onAccent).frame(height: 24)
            } else {
                Label("Watch", systemImage: "play.fill")
            }
        }
        .buttonStyle(MainButtonStyle())
        .disabled(model.page == nil || model.waiting)
        .mainAction(model.page != nil && !model.waiting)
        .accessibilityLabel(Text("Watch"))
        .accessibilityHint(Text(verbatim: model.device?.name ?? ""))
    }

    private var device: some View {
        NavigationLink(value: Route.devices(model)) {
            if let device = model.device {
                Label { Text(device.name) } icon: { Image(systemName: device.kind.icon) }
            } else if model.devices == nil, model.devicesTrouble == nil {
                ProgressView().frame(height: 20)
            } else {
                Text("No devices")
            }
        }
        .buttonStyle(SoftButtonStyle())
        .accessibilityLabel(Text("Play on"))
        .accessibilityValue(Text(verbatim: model.device?.name ?? ""))
    }

    private var episodes: some View {
        NavigationLink(value: Route.episodes(model)) { Image(systemName: "list.bullet") }
            .buttonStyle(SoftButtonStyle())
            .frame(width: 52)
            .accessibilityLabel(Text("Episodes"))
    }
}
