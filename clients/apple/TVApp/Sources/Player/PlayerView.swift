// SPDX-License-Identifier: MPL-2.0
// TV-009: the full-screen player of the tvOS app.
//
// DSN-055 (docs/design/tvos-glass-light.md, section 4.5): one glass panel at
// the bottom — the ring, the title and «ends at», the line with the times
// under it, a preview over the scrub head; Skip Intro and the next episode
// above it at the right; Down opens the sheet Info · Subtitles · Audio ·
// Video in the same place. The remote logic is in PlayerModel; this view only routes the commands of the focus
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
                    checking: request.checking,
                    onSubmit: { password in Task { await model.submitPassword(password) } },
                    onCancel: { close() }
                )
            case let .failed(message):
                FailureCard(message: message, palette: palette, onRetry: { Task { await model.retry() } }) { close() }
            case .playing:
                playing
            }
        }
        .task {
            model.onClose = { close() }
            await model.start()
        }
        .onDisappear {
            model.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        // BUG-734: a paused film still lets the screen saver come.
        .onChange(of: model.keepsAwake, initial: true) { _, on in
            UIApplication.shared.isIdleTimerDisabled = on
        }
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
                colors: [.clear, .black.opacity(model.playing ? 0.72 : 0.8)],
                startPoint: UnitPoint(x: 0.5, y: 0.5), endPoint: .bottom
            )
            .ignoresSafeArea()
            .opacity(model.osdVisible || !model.playing ? 1 : 0)
            .allowsHitTesting(false)

            remoteCatcher

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(alignment: .bottom) {
                    Spacer()
                    if model.upNextVisible, let next = model.target?.next {
                        UpNextCard(next: next, seconds: model.upNextSeconds, palette: palette)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else if let skip = model.activeSkip {
                        SkipButton(skip: skip, palette: palette)
                            .id(skip.startMs)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .padding(.bottom, model.panel != nil || model.osdVisible ? 28 : 0)
                if let panel = model.panel {
                    PlayerPanel(model: model, panel: panel, palette: palette)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else if model.osdVisible {
                    BottomBar(model: model, palette: palette)
                        .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 8)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.vertical, Theme.safeVertical)
            // The margins are counted from the edges of the screen.
            .ignoresSafeArea()
            .animation(.easeOut(duration: 0.25), value: model.osdVisible)
            .animation(
                model.panel == nil ? .easeOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.95),
                value: model.panel == nil
            )
            .animation(.easeOut(duration: 0.25), value: model.activeSkip?.startMs)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.upNextVisible)

            // BUG-802: a film that opens over a slow network is not a black
            // screen without a word.
            if model.buffering || model.isOpening {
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
        .accessibilityLabel(model.bar.map { Text($0.title(playing: model.playing)) } ?? Text(verbatim: model.heading))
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

extension PlayerModel.BarItem {
    func title(playing: Bool) -> LocalizedStringKey {
        switch self {
        case .start: "From the beginning"
        case .back: "10 seconds back"
        case .play: playing ? "Pause" : "Play"
        case .forward: "10 seconds forward"
        case .next: "Next episode"
        case .subtitles: "Subtitles"
        case .audio: "Audio"
        case .info: "Info"
        case .video: "Video"
        }
    }

    var symbol: String {
        switch self {
        case .start: "backward.end.fill"
        case .back: "gobackward.10"
        case .play: "play.fill"
        case .forward: "goforward.10"
        case .next: "forward.end.fill"
        case .subtitles: "captions.bubble"
        case .audio: "waveform"
        case .info: "info.circle"
        case .video: "gearshape.fill"
        }
    }
}

/// The controls of the computer's player on a TV (DSN-082): drops of glass
/// over the picture, the line of time under them. Left and right seek until
/// up goes to the buttons, so nobody has to aim to rewind.
private struct BottomBar: View {
    @ObservedObject var model: PlayerModel
    let palette: RedesignPalette

    var body: some View {
        let at = model.scrubMs ?? model.positionMs
        VStack(spacing: 26) {
            // Room for the name of the button in focus.
            VStack(spacing: 48) {
                heading
                ZStack {
                    drop(height: 104) {
                        ForEach(model.transport, id: \.self) { item in
                            if item == .play { play } else { button(item, size: 80, glyph: 38) }
                        }
                        // Nothing after this film: its place stays, pause is in
                        // the middle of the screen.
                        if !model.hasNext {
                            button(.next, size: 80, glyph: 38)
                                .opacity(0.3)
                                .accessibilityHidden(true)
                        }
                    }
                    HStack {
                        // The own sound of the film, when a phone has turned
                        // it down: the remote of the TV sets the TV's.
                        if model.volume < 100 { volume }
                        Spacer()
                        drop(height: 88) {
                            ForEach(PlayerModel.BarItem.side, id: \.self) { button($0, size: 72, glyph: 32) }
                        }
                    }
                }
            }
            // The picture under the head takes their place.
            .opacity(model.scrubMs == nil ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: model.scrubMs == nil)
            HStack(spacing: 28) {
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
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player-osd")
    }

    private var heading: some View {
        HStack(alignment: .lastTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.heading)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .accessibilityIdentifier("player-title")
                if let sub = model.subheading {
                    Text(sub)
                        .font(.system(size: 27))
                        .foregroundStyle(palette.accent2)
                        .lineLimit(1)
                        .accessibilityIdentifier("player-subheading")
                }
            }
            Spacer()
            if let ends = model.endsAt {
                Text("Ends at \(ends.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 27).monospacedDigit())
                    .foregroundStyle(palette.accent2)
                    .fixedSize()
                    .accessibilityIdentifier("player-ends-at")
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 8)
    }

    private func drop(height: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 14, content: content)
            .padding(.horizontal, 12)
            .frame(height: height)
            .glass(cornerRadius: height / 2)
    }

    private var play: some View {
        let on = model.bar == .play
        let share = model.durationMs > 0 ? Double(model.positionMs) / Double(model.durationMs) : 0
        // The ring says what OK does now and how much of the film is behind.
        return LightRing(size: 84, progress: max(share, 0.001), icon: model.playing ? .pause : .play, glyph: 36)
            .overlay {
                if on {
                    Circle().fill(palette.focusFill)
                    Image(systemName: model.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(palette.focusLabel)
                }
            }
            .modifier(Focused(on: on))
            .overlay {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(model.playing ? Text("Playing") : Text("Paused"))
                    .accessibilityIdentifier(model.playing ? "player-playing" : "player-paused")
            }
    }

    private func button(_ item: PlayerModel.BarItem, size: CGFloat, glyph: CGFloat) -> some View {
        let on = model.bar == item
        return Image(systemName: item.symbol)
            .font(.system(size: glyph, weight: .medium))
            .foregroundStyle(on ? palette.focusLabel : palette.text)
            .frame(width: size, height: size)
            .background { if on { Circle().fill(palette.focusFill) } }
            .modifier(Focused(on: on))
            // The signs alone are not for everybody: the one in focus is
            // named.
            .overlay(alignment: .top) {
                if on, PlayerModel.BarItem.side.contains(item) {
                    Text(item.title(playing: model.playing))
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(palette.text)
                        .fixedSize()
                        .shadow(color: .black.opacity(0.7), radius: 6)
                        .offset(y: -50)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(item.title(playing: model.playing)))
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("player-bar-\(item.rawValue)")
    }

    private var volume: some View {
        drop(height: 88) {
            Image(systemName: model.volume < 1 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(palette.text)
                .frame(width: 64)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.text.opacity(0.22)).frame(width: 190, height: 8)
                Capsule().fill(palette.text).frame(width: 190 * model.volume / 100, height: 8)
            }
            .padding(.trailing, 22)
        }
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int(model.volume)) %")
        .accessibilityIdentifier("player-volume")
    }
}

private struct Focused: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(on && !reduceMotion ? 1.12 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: on)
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
            .font(.system(size: 29, weight: .medium).monospacedDigit())
            .accessibilityElement()
            .accessibilityLabel(Text(text))
            .accessibilityAddTraits(.isStaticText)
    }
}

private struct Scrubber: View {
    @ObservedObject var model: PlayerModel
    let palette: RedesignPalette

    static let height: CGFloat = 28
    private static let head = CGSize(width: 34, height: 22)
    /// From the line to the lower edge of the preview, which has the time on
    /// it.
    private static let previewGap: CGFloat = 44

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let total = Double(max(model.durationMs, 1))
            let at = { (ms: UInt64) in CGFloat(min(1, Double(ms) / total)) * width }
            let scrub = model.scrubMs.map(at)
            // The head leads: it follows the remote while scrubbing, and the
            // place that plays stays marked by the end of the white line.
            let head = scrub ?? at(model.positionMs)
            ZStack(alignment: .leading) {
                line(palette.text.opacity(0.2), to: width)
                line(palette.text.opacity(0.25), to: at(max(model.bufferedMs, model.positionMs)))
                line(palette.text, to: at(model.positionMs))
                // Skip segments are gaps in the line.
                ForEach(Array((model.target?.skipSegments ?? []).enumerated()), id: \.offset) { _, s in
                    Rectangle().fill(palette.bg.opacity(0.55))
                        .frame(width: max(4, at(s.endMs) - at(s.startMs)), height: thickness)
                        .offset(x: at(s.startMs))
                }
                Capsule()
                    .fill(palette.text)
                    .frame(width: Self.head.width, height: Self.head.height)
                    .shadow(color: .black.opacity(0.4), radius: 6)
                    // Away on the buttons: left and right do not seek there.
                    .opacity(model.bar == nil ? 1 : 0)
                    .offset(x: min(max(head - Self.head.width / 2, 0), max(0, width - Self.head.width)))
                if let scrub {
                    // Kept on the panel at both ends of the timeline.
                    let half = ScrubHead.picture.width / 2
                    ScrubHead(model: model, palette: palette)
                        .position(
                            x: model.scrubPreview == nil ? scrub : min(max(scrub, half), max(half, width - half)),
                            y: -Self.previewGap - (model.scrubPreview == nil ? 0 : ScrubHead.picture.height / 2)
                        )
                }
            }
            .frame(height: Self.height)
        }
        .frame(height: Self.height)
        .animation(.easeOut(duration: 0.15), value: model.scrubMs == nil)
        .accessibilityElement()
        .accessibilityIdentifier("player-scrubber")
        .accessibilityLabel("Position")
        .accessibilityValue(TimeText.clock(model.scrubMs ?? model.positionMs))
    }

    private var thickness: CGFloat { model.scrubMs == nil ? 8 : 12 }

    private func line(_ colour: Color, to width: CGFloat) -> some View {
        Capsule().fill(colour).frame(width: width, height: thickness)
    }
}

/// The scrub head: a preview frame when the core has previews of the
/// file (PLAY-009), and the time on its lower edge.
private struct ScrubHead: View {
    static let picture = CGSize(width: 416, height: 234)

    @ObservedObject var model: PlayerModel
    let palette: RedesignPalette

    var body: some View {
        if let image = model.scrubPreview {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(16 / 9, contentMode: .fill)
                .frame(width: Self.picture.width, height: Self.picture.height)
                .clipShape(RoundedRectangle(cornerRadius: Look.cardRadius, style: .continuous))
                .overlay { LampRim(radius: Look.cardRadius) }
                .overlay(alignment: .bottom) { time.alignmentGuide(.bottom) { $0[VerticalAlignment.center] } }
        } else {
            time
        }
    }

    private var time: some View {
        Text(TimeText.clock(model.scrubMs ?? model.positionMs))
            .font(.system(size: 28, weight: .semibold).monospacedDigit())
            .foregroundStyle(palette.focusLabel)
            .fixedSize()
            .padding(.horizontal, 18)
            .frame(height: 46)
            .background(Capsule().fill(palette.focusFill))
            .accessibilityIdentifier("player-scrub-time")
    }
}

// MARK: - Skip and Next Up

/// White for a while, then matte in the same place: OK skips all the time.
private struct SkipButton: View {
    static let bright: Duration = .seconds(6)

    let skip: PlaySkipSegment
    let palette: RedesignPalette
    @State private var fresh = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let white = fresh || voiceOver || contrast == .increased
        HStack(spacing: 14) {
            Image(systemName: "forward.end.fill")
            Text(title)
        }
        .font(.system(size: 31, weight: .medium))
        .foregroundStyle(white ? palette.focusLabel : palette.text)
        .padding(.horizontal, 36)
        .frame(height: 72)
        .background {
            Capsule()
                .fill(white ? palette.focusFill : palette.surface.opacity(Look.flatVeil))
                .overlay { Capsule().strokeBorder(palette.edge, lineWidth: 1).opacity(white ? 0 : 1) }
                .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
        }
        .overlay { LampRim(radius: 36, corners: .circular).opacity(white ? 1 : 0) }
        .animation(.easeOut(duration: 0.4), value: white)
        .task(id: skip.startMs) {
            fresh = true
            try? await Task.sleep(for: Self.bright)
            if !Task.isCancelled { fresh = false }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player-skip")
    }

    private var title: LocalizedStringKey {
        switch skip.kind {
        case .intro: "Skip Intro"
        case .recap: "Skip Recap"
        case .credits: "Skip Credits"
        case .preview: "Skip Preview"
        }
    }
}

/// The next episode: OK plays it now, the ring runs out and it plays itself.
private struct UpNextCard: View {
    let next: PlayNext
    let seconds: Int
    let palette: RedesignPalette
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var episode: String? {
        guard let s = next.season, let e = next.episode else { return nil }
        return "S\(Int(s)) · E\(Int(e))"
    }

    var body: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 6) {
                Text([String(localized: "Up Next"), episode].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 25))
                    .foregroundStyle(palette.accent2)
                    .lineLimit(1)
                Text(next.title)
                    .font(.system(size: 31, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LightRing(size: 72, progress: max(0.02, Double(seconds) / Double(PlayerModel.upNextCountdown)))
                .animation(.linear(duration: 1), value: seconds)
        }
        .padding(.horizontal, 32)
        .frame(width: 560, height: 160)
        .glass(cornerRadius: Look.panelRadius)
        .accessibilityElement(children: .combine)
        .accessibilityValue(voiceOver ? Text(verbatim: "") : Text("Starts in \(seconds) s"))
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
    let onRetry: () -> Void
    let onClose: () -> Void
    @FocusState private var retryFocused: Bool

    var body: some View {
        VStack(spacing: 24) {
            Text("This title can't be played")
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(palette.text)
            Text(message)
                .font(.system(size: 29))
                .foregroundStyle(palette.accent2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1000)
                .accessibilityIdentifier("player-error")
            HStack(spacing: 24) {
                Button("Try again", action: onRetry)
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .focused($retryFocused)
                    .accessibilityIdentifier("player-error-retry")
                Button("Back", action: onClose)
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("player-error-back")
            }
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.black.opacity(0.7).ignoresSafeArea() }
        .onAppear { retryFocused = true }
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
