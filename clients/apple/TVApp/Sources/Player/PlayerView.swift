// SPDX-License-Identifier: MPL-2.0
// TV-009: the full-screen player of the tvOS app in the v2 redesign style
// (docs/design/vision-v2.md, palette-v2.md): «жидкое стекло» panels over
// the picture, the app palette («Оникс»), soft motion (motion/osd:
// fade and an 8 pt slide in 0.25 s, auto-hide after 4 s).
//
// Layout (01 §2.2, Player OSD; DSN-048): the title and «ends at», under them
// the bar — elapsed, the line with a preview over the scrub head, remaining; Skip Intro and the Next Up card at the bottom right; Down
// opens the panel Info · Subtitles · Audio · Video at the top. The remote
// logic is in PlayerModel; this view only routes the commands of the focus
// engine to it.
import PACore
import SwiftUI

struct PlayerView: View {
    @StateObject private var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.videoStarted) private var videoStarted
    @FocusState private var catcherFocused: Bool
    private let palette = RedesignPalette.current

    init(itemID: String, startAt: UInt64? = nil, library: PlaybackLibrary) {
        _model = StateObject(wrappedValue: PlayerModel(itemID: itemID, startAt: startAt, library: library))
    }

    init(model: PlayerModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea().accessibilityIdentifier("player")
            if let video = model.backend?.videoView {
                // Another engine has another view: without its own identity
                // the screen would keep the view of the closed engine.
                VideoSurface(view: video).id(ObjectIdentifier(video)).ignoresSafeArea()
            }
            switch model.phase {
            case .preparing:
                PreparingCard(title: model.heading.isEmpty ? nil : model.heading, palette: palette) { close() }
            case let .needsPassword(request):
                SourcePasswordSheet(
                    sourceName: request.sourceName,
                    username: request.username,
                    refused: request.refused,
                    onSubmit: { password in Task { await model.submitPassword(password) } },
                    onCancel: { close() }
                )
            case let .failed(message):
                FailureCard(message: message, palette: palette) { close() }
            case .playing:
                playing
            }
        }
        .task {
            model.onClose = { close() }
            await model.start()
        }
        .onDisappear { model.stop() }
        .onAppear { videoStarted() }
        .quietInterfaceSounds()
        // The TV button, the screensaver or another app: pause and save
        // the place now; tvOS may end a suspended app without asking.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.enterForeground() } else { model.enterBackground() }
        }
    }

    private func close() {
        model.stop()
        dismiss()
    }

    // MARK: Playing

    private var playing: some View {
        ZStack {
            // Darkening under the controls; deeper while paused (01 §2.2).
            LinearGradient(
                colors: [.clear, .black.opacity(model.playing ? 0.55 : 0.7)],
                startPoint: .center, endPoint: .bottom
            )
            .ignoresSafeArea()
            .opacity(model.osdVisible || !model.playing ? 1 : 0)
            .allowsHitTesting(false)

            remoteCatcher

            VStack(spacing: 0) {
                if let panel = model.panel {
                    PlayerPanel(model: model, panel: panel, palette: palette)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    Spacer()
                    if model.upNextVisible, let next = model.target?.next {
                        UpNextCard(next: next, seconds: model.upNextSeconds, palette: palette)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if let skip = model.activeSkip {
                        SkipButton(kind: skip.kind, palette: palette)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .padding(.bottom, 28)
                if model.osdVisible, model.panel == nil {
                    BottomBar(model: model, palette: palette)
                        .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 8)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.vertical, Theme.safeVertical)
            .animation(.easeOut(duration: 0.25), value: model.osdVisible)
            .animation(.easeOut(duration: 0.25), value: model.activeSkip?.startMs)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.upNextVisible)

            if model.buffering {
                ProgressView()
                    .scaleEffect(1.6)
                    .tint(palette.text)
                    .padding(36)
                    .glass(.thin, cornerRadius: 60)
                    .accessibilityIdentifier("player-buffering")
            }
        }
    }

    /// The one focusable element while no panel is open: it receives every
    /// remote command (arrows, Select, Play/Pause, Menu) and gives it to
    /// the model, the same on a Siri Remote and on a remote without a
    /// touchpad.
    private var remoteCatcher: some View {
        Button {
            model.select()
        } label: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(CatcherStyle())
        .ignoresSafeArea()
        .focused($catcherFocused)
        .disabled(model.panel != nil)
        .onMoveCommand { direction in
            switch direction {
            case .left: model.move(.left)
            case .right: model.move(.right)
            case .up: model.move(.up)
            case .down: model.move(.down)
            @unknown default: break
            }
        }
        .onPlayPauseCommand { model.playPause() }
        .onExitCommand {
            if !model.menu() { close() }
        }
        .onAppear { catcherFocused = true }
        .onChange(of: model.panel) { _, panel in
            if panel == nil { catcherFocused = true }
        }
        .accessibilityIdentifier("player-surface")
        .accessibilityValue(model.playing ? "playing" : "paused")
    }
}

/// A button that draws nothing and has no focus effect.
private struct CatcherStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// The engine's video view inside SwiftUI.
private struct VideoSurface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context _: Context) -> UIView { view }
    func updateUIView(_: UIView, context _: Context) {}
}

// MARK: - Bottom bar

/// The bar of the player (DSN-048), the same as on the other devices: one
/// nearly black panel with the time, the line and what is left. The remote
/// plays, pauses and seeks by itself, so there are no buttons to aim at;
/// the sign on the left says what it does now.
private struct BottomBar: View {
    @ObservedObject var model: PlayerModel
    let palette: RedesignPalette

    var body: some View {
        let at = model.scrubMs ?? model.positionMs
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .lastTextBaseline, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    if let sub = model.subheading {
                        Text(sub)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                            .accessibilityIdentifier("player-subheading")
                    }
                    Text(model.heading)
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .accessibilityIdentifier("player-title")
                }
                Spacer()
                if let ends = model.endsAt {
                    Text("Ends at \(ends.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 26, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.text.opacity(0.85))
                        .accessibilityIdentifier("player-ends-at")
                }
            }
            .padding(.horizontal, 12)
            .shadow(color: .black.opacity(0.5), radius: 12)

            HStack(spacing: 28) {
                Image(systemName: model.playing ? "play.fill" : "pause.fill")
                    .font(.system(size: 34, weight: .bold))
                    .frame(width: 44)
                    .contentTransition(.opacity)
                    .accessibilityLabel(model.playing ? Text("Playing") : Text("Paused"))
                    .accessibilityIdentifier(model.playing ? "player-playing" : "player-paused")
                TimeLabel(text: TimeText.clock(at), widest: model.durationMs, alignment: .leading)
                    .accessibilityIdentifier("player-elapsed")
                Scrubber(model: model, palette: palette)
                TimeLabel(
                    text: "−" + TimeText.clock(model.durationMs > at ? model.durationMs - at : 0),
                    widest: model.durationMs,
                    alignment: .trailing
                )
                .accessibilityIdentifier("player-remaining")
            }
            .foregroundStyle(palette.text)
            .padding(.horizontal, 36)
            .padding(.vertical, 30)
            .background {
                let shape = RoundedRectangle(cornerRadius: 40, style: .continuous)
                shape.fill(.black.opacity(0.62))
                    .background(Color.clear.glass(.thin, cornerRadius: 40))
                    .overlay(shape.strokeBorder(palette.text.opacity(0.1)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player-osd")
    }
}

/// A time as wide as the longest one of the film, so the line keeps its
/// place while the digits change.
private struct TimeLabel: View {
    let text: String
    let widest: UInt64
    let alignment: Alignment

    var body: some View {
        Text("−" + TimeText.clock(widest))
            .hidden()
            .overlay(alignment: alignment) { Text(text).fixedSize() }
            .font(.system(size: 30, weight: .semibold).monospacedDigit())
            .accessibilityElement()
            .accessibilityLabel(Text(text))
            .accessibilityAddTraits(.isStaticText)
    }
}

private struct Scrubber: View {
    @ObservedObject var model: PlayerModel
    let palette: RedesignPalette

    private static let line: CGFloat = 14
    private static let pill = CGSize(width: 40, height: 28)

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let total = Double(max(model.durationMs, 1))
            let at = { (ms: UInt64) in CGFloat(min(1, Double(ms) / total)) * width }
            let head = model.scrubMs.map(at)
            // The pill leads: it follows the remote while scrubbing, and the
            // place that plays stays marked by the end of the white line.
            let pill = head ?? at(model.positionMs)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.text.opacity(0.2)).frame(height: Self.line)
                Capsule().fill(palette.text.opacity(0.22))
                    .frame(width: at(max(model.bufferedMs, model.positionMs)), height: Self.line)
                Capsule().fill(palette.text)
                    .frame(width: at(model.positionMs), height: Self.line)
                // Skip segments as soft marks under the line.
                ForEach(Array((model.target?.skipSegments ?? []).enumerated()), id: \.offset) { _, s in
                    Capsule().fill(palette.accent2.opacity(0.5))
                        .frame(width: max(4, at(s.endMs) - at(s.startMs)), height: 4)
                        .offset(x: at(s.startMs), y: 15)
                }
                Capsule()
                    .fill(palette.text)
                    .overlay(Capsule().strokeBorder(palette.accent, lineWidth: head == nil ? 0 : 4))
                    .frame(width: Self.pill.width, height: Self.pill.height)
                    .scaleEffect(head == nil ? 0.86 : 1)
                    .shadow(color: .black.opacity(0.4), radius: 6)
                    .offset(x: min(max(pill - Self.pill.width / 2, 0), max(0, width - Self.pill.width)))
                if let head {
                    // Above the bar, clear of the title row; kept on screen
                    // at both ends of the timeline.
                    let hasImage = model.scrubPreview != nil
                    let height: CGFloat = hasImage ? 240 : 56
                    ScrubHead(model: model, palette: palette)
                        .frame(width: 320, height: height, alignment: .bottom)
                        .position(x: min(max(head, 160), max(160, width - 160)), y: -height / 2 - 130)
                }
            }
            .frame(height: Self.pill.height)
        }
        .frame(height: Self.pill.height)
        .accessibilityElement()
        .accessibilityIdentifier("player-scrubber")
        .accessibilityValue(TimeText.clock(model.scrubMs ?? model.positionMs))
    }
}

/// The scrub head: a preview frame when the core has previews of the
/// file (PLAY-009), and the time under it.
private struct ScrubHead: View {
    @ObservedObject var model: PlayerModel
    let palette: RedesignPalette

    var body: some View {
        let at = model.scrubMs ?? model.positionMs
        VStack(spacing: 10) {
            if let image = model.scrubPreview {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .frame(width: 320, height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.edgeStrong))
            }
            Text(TimeText.clock(at))
                .font(.system(size: 28, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.focusLabel)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Capsule().fill(palette.focusFill))
                .accessibilityIdentifier("player-scrub-time")
        }
    }
}

// MARK: - Skip and Next Up

private struct SkipButton: View {
    let kind: PlaySkipKind
    let palette: RedesignPalette

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "forward.end.fill")
            Text(title)
        }
        .font(.system(size: 28, weight: .semibold))
        .foregroundStyle(palette.onAccent)
        .padding(.horizontal, 34)
        .padding(.vertical, 18)
        .background(Capsule().fill(palette.accent))
        .overlay(Capsule().strokeBorder(palette.text.opacity(0.25)))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player-skip")
    }

    private var title: LocalizedStringKey {
        switch kind {
        case .intro: "Skip Intro"
        case .recap: "Skip Recap"
        case .credits: "Skip Credits"
        case .preview: "Skip Preview"
        }
    }
}

private struct UpNextCard: View {
    let next: PlayNext
    let seconds: Int
    let palette: RedesignPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Up Next")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(palette.accent2)
                .textCase(.uppercase)
            if let s = next.season, let e = next.episode {
                Text("S\(Int(s)) · E\(Int(e))")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(palette.textMuted)
            }
            Text(next.title)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(palette.text)
                .lineLimit(2)
            HStack(spacing: 12) {
                Image(systemName: "play.fill")
                Text("Starts in \(seconds) s")
            }
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(palette.onAccent)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(Capsule().fill(palette.accent))
            ProgressView(value: Double(PlayerModel.upNextCountdown - seconds), total: Double(PlayerModel.upNextCountdown))
                .tint(palette.accent)
        }
        .padding(30)
        .frame(width: 520, alignment: .leading)
        .glass(.regular, cornerRadius: 36)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player-up-next")
    }
}

// MARK: - States

private struct PreparingCard: View {
    let title: String?
    let palette: RedesignPalette
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 24) {
            ProgressView().scaleEffect(1.5).tint(palette.text)
            if let title {
                Text(title)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(palette.text)
            }
        }
        .padding(60)
        .glass(.regular, cornerRadius: 44)
        // Focusable so Menu reaches it: leaving while the source answers
        // closes the player (the model then opens nothing).
        .focusable()
        .focused($focused)
        .onAppear { focused = true }
        .onExitCommand(perform: onCancel)
        .accessibilityIdentifier("player-preparing")
    }
}

private struct FailureCard: View {
    let message: String
    let palette: RedesignPalette
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 56))
                .foregroundStyle(palette.accent)
            Text("This title can't be played")
                .font(.system(size: 38, weight: .bold))
                .foregroundStyle(palette.text)
            Text(message)
                .font(.system(size: 26))
                .foregroundStyle(palette.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1000)
                .accessibilityIdentifier("player-error")
            Button("Back", action: onClose)
                .accessibilityIdentifier("player-error-back")
        }
        .padding(60)
        .glass(.thick, cornerRadius: 48)
        .onExitCommand(perform: onClose)
    }
}

enum TimeText {
    /// "1:02:03" or "12:34".
    static func clock(_ ms: UInt64) -> String {
        let total = Int(ms / 1000)
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
