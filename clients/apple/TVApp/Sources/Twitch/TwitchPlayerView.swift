// SPDX-License-Identifier: MPL-2.0
// TV-012: the Twitch player: the picture on the left, the chat on the right
// (read only; «Reply on your phone» shows a code for the phone). Any press
// shows the controls, they fade after a few seconds; Menu closes what is
// open, then the player. Left and right move by 10 s in a recording.
import AVFoundation
import PACore
import SwiftUI

struct TwitchPlayerView: View {
    @StateObject private var model: TwitchPlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.videoStarted) private var videoStarted
    @AppStorage("twitch_chat_visible") private var chatVisible = true
    @State private var controls = true
    @State private var activity = 0
    @State private var choosesQuality = false
    @State private var showsPhone = false
    @FocusState private var focus: Control?

    enum Control: Hashable { case catcher, play, back, forward, chat, quality, phone }

    static let chatWidth: CGFloat = 460
    static let hideDelay: Duration = .seconds(5)

    init(target: TwitchPlayTarget, twitch: TwitchBrowsing) {
        _model = StateObject(wrappedValue: TwitchPlayerModel(target: target, twitch: twitch))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea().accessibilityIdentifier("twitch-player")
            HStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    PlayerSurface(player: model.player)
                    if case .playing = model.phase { overlay }
                }
                if chatVisible, !failed {
                    TwitchChatView(chat: model.chat, live: model.target.isLive)
                        .frame(width: Self.chatWidth)
                        .transition(.move(edge: .trailing))
                }
            }
            .ignoresSafeArea()
            switch model.phase {
            case .opening: ProgressView().scaleEffect(1.6)
            case let .failed(text): failure(text)
            case .playing: EmptyView()
            }
            if showsPhone { phoneCard }
        }
        .animation(.easeInOut(duration: 0.3), value: chatVisible)
        .animation(.easeOut(duration: 0.25), value: controls)
        .task {
            videoStarted()
            await model.start()
        }
        .task(id: activity) {
            try? await Task.sleep(for: Self.hideDelay)
            if !Task.isCancelled, !model.paused, !showsPhone, !choosesQuality { hideControls() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
            if controls { activity += 1 }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { model.enterBackground() } }
        .onPlayPauseCommand {
            model.togglePause()
            wake()
        }
        .onExitCommand {
            if showsPhone {
                showsPhone = false
                focus = .phone
            } else if controls, model.phase == .playing, !model.paused {
                hideControls()
            } else {
                close()
            }
        }
        .onDisappear { model.stop() }
        .quietInterfaceSounds()
        .confirmationDialog("Quality", isPresented: $choosesQuality) {
            ForEach(model.qualities, id: \.url) { quality in
                Button(title(quality)) { model.choose(quality) }
            }
        }
    }

    private var failed: Bool { if case .failed = model.phase { true } else { false } }

    private func close() {
        model.stop()
        dismiss()
    }

    private func title(_ quality: TwitchQuality) -> String {
        let name = quality.audioOnly ? String(localized: "Audio only") : quality.name
        return quality == model.quality ? "✓ " + name : name
    }

    private func hideControls() {
        controls = false
        focus = .catcher
    }

    private func wake() {
        if !controls {
            controls = true
            focus = .play
        }
        activity += 1
    }

    // MARK: Controls

    @ViewBuilder
    private var overlay: some View {
        if controls {
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            bar.transition(.opacity)
        } else {
            Button { wake() } label: { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(InvisibleButtonStyle())
                .focused($focus, equals: .catcher)
                .onMoveCommand { direction in
                    switch direction {
                    case .left: model.skip(-TwitchPlayerModel.skipMs)
                    case .right: model.skip(TwitchPlayerModel.skipMs)
                    default: break
                    }
                    wake()
                }
                .onAppear { focus = .catcher }
                .accessibilityIdentifier("twitch-surface")
        }
        if model.buffering {
            ProgressView().scaleEffect(1.6).frame(maxHeight: .infinity)
        }
    }

    private var bar: some View {
        let p = V2.palette
        let channel = model.target.channel
        return VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 18) {
                    if model.target.isLive { LiveBadge() }
                    Text(channel.name)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(p.accent2)
                        .accessibilityIdentifier("twitch-player-channel")
                    if let category = model.chapter?.title ?? channel.stream?.category, model.target.isLive || model.chapter != nil {
                        Text(category)
                            .font(.system(size: 26))
                            .foregroundStyle(p.text.opacity(0.8))
                            .accessibilityIdentifier("twitch-player-category")
                    }
                }
                Text(model.target.title)
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(p.text)
            }
            .lineLimit(1)
            if !model.target.isLive { timeline }
            HStack(spacing: 18) {
                button(.play, model.paused ? "play.fill" : "pause.fill",
                       model.paused ? String(localized: "Watch") : String(localized: "Pause"), on: true) { model.togglePause() }
                if !model.target.isLive {
                    button(.back, "backward.end.fill", String(localized: "Previous chapter")) { model.skipChapter(forward: false) }
                        .disabled(model.chapters.isEmpty)
                    button(.forward, "forward.end.fill", String(localized: "Next chapter")) { model.skipChapter(forward: true) }
                        .disabled(model.chapters.isEmpty)
                }
                Spacer()
                button(.chat, "bubble.left.and.bubble.right.fill",
                       chatVisible ? String(localized: "Hide chat") : String(localized: "Show chat"), on: chatVisible) {
                    chatVisible.toggle()
                }
                button(.quality, "slider.horizontal.3", String(localized: "Quality")) { choosesQuality = true }
                button(.phone, "iphone", String(localized: "Reply on your phone")) { showsPhone = true }
            }
            .focusSection()
        }
        .padding(.horizontal, Theme.safeHorizontal)
        .padding(.bottom, Theme.safeVertical)
        .defaultFocus($focus, .play)
        .onAppear { focus = .play }
    }

    private var timeline: some View {
        let p = V2.palette
        let total = Double(max(1, model.durationMs))
        return VStack(spacing: 10) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.progressTrack)
                    Capsule().fill(p.accent).frame(width: geo.size.width * min(1, Double(model.positionMs) / total))
                    ForEach(model.chapters.dropFirst(), id: \.startMs) { chapter in
                        Rectangle().fill(p.bg).frame(width: 4)
                            .offset(x: geo.size.width * min(1, Double(chapter.startMs) / total))
                    }
                }
            }
            .frame(height: 8)
            HStack {
                Text(TimeText.clock(model.positionMs)).accessibilityIdentifier("twitch-player-time")
                Spacer()
                Text(TimeText.clock(model.durationMs))
            }
            .font(.system(size: 23, weight: .medium).monospacedDigit())
            .foregroundStyle(p.textMuted)
        }
    }

    private func button(
        _ id: Control, _ symbol: String, _ label: String, on: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            activity += 1
        } label: {
            Image(systemName: symbol).font(.system(size: 30, weight: .semibold))
        }
        .buttonStyle(RoundControlStyle(size: 84, on: on))
        .focused($focus, equals: id)
        .accessibilityIdentifier("twitch-control-\(id)")
        .accessibilityLabel(label)
    }

    // MARK: Cards

    private func failure(_ text: String) -> some View {
        HStack(spacing: 60) {
            VStack(alignment: .leading, spacing: 26) {
                Text(model.target.channel.name)
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(V2.palette.text)
                Text(text)
                    .font(.system(size: 30))
                    .foregroundStyle(V2.palette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("twitch-player-error")
                Button("Back") { close() }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .accessibilityIdentifier("twitch-player-back")
            }
            .frame(width: 640, alignment: .leading)
            QRCode(text: model.target.isLive ? model.target.channel.pageURL : "https://www.twitch.tv/videos/" + videoID)
                .frame(width: 260, height: 260)
        }
        .padding(56)
        .glass(.thick, cornerRadius: 48)
    }

    private var videoID: String {
        if case let .video(video, _) = model.target { video.id } else { "" }
    }

    private var phoneCard: some View {
        VStack(spacing: 28) {
            Text("Reply on your phone")
                .font(.system(size: 38, weight: .bold))
                .foregroundStyle(V2.palette.text)
            QRCode(text: model.target.channel.chatURL).frame(width: 340, height: 340)
            Text("Point your phone's camera at the code: the chat of the channel opens there.")
                .font(.system(size: 26))
                .foregroundStyle(V2.palette.textMuted)
                .multilineTextAlignment(.center)
                .frame(width: 560)
            Button("Done") {
                showsPhone = false
                focus = .phone
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .accessibilityIdentifier("twitch-phone-done")
        }
        .padding(56)
        .glass(.thick, cornerRadius: 48)
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("twitch-phone")
    }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    }

    func makeUIView(context _: Context) -> Surface {
        let view = Surface()
        view.backgroundColor = .black
        view.playerLayer?.player = player
        view.playerLayer?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_: Surface, context _: Context) {}
}

// MARK: - Chat

struct TwitchChatView: View {
    @ObservedObject var chat: TwitchChatModel
    let live: Bool

    var body: some View {
        let p = V2.palette
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text("Chat").font(.system(size: 28, weight: .bold)).foregroundStyle(p.text)
                Spacer()
                if live, !chat.connected, chat.note == nil { ProgressView() }
            }
            .frame(height: 44)
            .padding(.top, Theme.safeVertical)
            .padding(.bottom, 18)
            if let note = chat.note {
                Text(note)
                    .font(.system(size: 24))
                    .foregroundStyle(p.textMuted)
                    .accessibilityIdentifier("twitch-chat-note")
            }
            // The newest line at the bottom; older ones leave at the top.
            Color.clear.overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(chat.lines.suffix(30)) { ChatLineView(line: $0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .clipped()
        }
        .padding(.leading, 26)
        .padding(.trailing, 44)
        .padding(.bottom, Theme.safeVertical)
        .background(p.bg)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("twitch-chat")
    }
}

private struct ChatLineView: View {
    let line: TwitchChatLine

    var body: some View {
        let p = V2.palette
        VStack(alignment: .leading, spacing: 4) {
            if let notice = line.notice {
                Text(notice).font(.system(size: 20, weight: .semibold)).foregroundStyle(p.accent2)
            }
            EmoteText(line: line)
        }
    }
}

/// Name, text and emotes as one wrapping text.
private struct EmoteText: View {
    let line: TwitchChatLine
    @State private var emotes: [String: UIImage] = [:]
    private static let height: CGFloat = 30

    var body: some View {
        text
            .font(.system(size: 24))
            .foregroundStyle(V2.palette.text.opacity(0.92))
            .fixedSize(horizontal: false, vertical: true)
            .task(id: line.id) {
                for url in Set(line.parts.compactMap(\.emoteUrl)) {
                    guard let address = URL(string: url), let image = await CachedImageLoader.shared.image(address) else { continue }
                    emotes[url] = await Self.fitted(image)
                }
            }
    }

    private static func fitted(_ image: UIImage) async -> UIImage {
        let width = image.size.width * height / max(1, image.size.height)
        return await image.byPreparingThumbnail(ofSize: CGSize(width: width, height: height)) ?? image
    }

    private var text: Text {
        let name = Text(line.name).bold().foregroundColor(Color(chatHex: line.color) ?? V2.palette.accent2)
        return line.parts.reduce(name + Text(verbatim: ": ")) { text, part in
            if let url = part.emoteUrl, let image = emotes[url] {
                return text + Text(Image(uiImage: image)).baselineOffset(-6)
            }
            return text + Text(verbatim: part.text)
        }
    }
}

extension Color {
    /// `#RRGGBB` of a chat user, lightened until it reads on the dark panel.
    init?(chatHex hex: String?) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        var rgb = [16, 8, 0].map { Double((value >> $0) & 0xFF) / 255 }
        let light = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
        if light < 0.45 {
            let mix = (0.45 - light) / (1 - light)
            rgb = rgb.map { $0 + (1 - $0) * mix }
        }
        self.init(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2], opacity: 1)
    }
}
