// SPDX-License-Identifier: MPL-2.0
// TV-013: the full-screen music player, laid out like Apple's Music app on
// the TV: the cover, the title and the controls on the left; the lyrics
// that follow the song, or the queue, on the right. Without lyrics the
// cover stands in the middle.
// Left alone for a while it becomes a quiet screensaver: the controls fade,
// the picture drifts slowly, so nothing burns into an OLED panel. Any press
// brings the controls back; Menu leaves, the music goes on.
import PACore
import SwiftUI

struct NowPlayingView: View {
    enum Side { case lyrics, queue }

    /// Nobody touched the remote for this long.
    static let idleDelay: Duration = .seconds(12)

    @EnvironmentObject private var player: MusicPlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var side: Side? = .lyrics
    @State private var idle = false
    @State private var activity = 0
    @State private var tint: Color?
    @FocusState private var focus: Control?

    enum Control: Hashable { case wake, scrubber, shuffle, previous, play, next, repeatMode, lyrics, queue }

    private var p: RedesignPalette { V2.palette }

    private var hasLyrics: Bool {
        if case .none = player.lyrics { return false }
        return true
    }

    private var showsSide: Bool {
        switch side {
        case .lyrics: hasLyrics
        // The queue is for choosing: it leaves with the controls.
        case .queue: !idle
        case nil: false
        }
    }

    var body: some View {
        ZStack {
            p.bg.ignoresSafeArea()
            AmbientBackground(tint: tint)
            Drift(active: idle && !reduceMotion) {
                HStack(spacing: 100) {
                    if let track = player.current { main(track) }
                    if showsSide { sidePanel.transition(.opacity) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, Theme.safeHorizontal + 20)
                .padding(.vertical, Theme.safeVertical)
            }
            if idle { wakeCatcher }
        }
        .animation(.easeInOut(duration: 0.5), value: showsSide)
        .animation(.easeInOut(duration: idle ? 1.2 : 0.3), value: idle)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-playing")
        .onPlayPauseCommand {
            player.togglePlayPause()
            touched()
        }
        .onExitCommand { player.showsNowPlaying = false }
        // Any move of the focus, in the queue and the lyrics too.
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
            if !idle { activity += 1 }
        }
        .task(id: activity) {
            try? await Task.sleep(for: Self.idleDelay)
            if !Task.isCancelled { idle = true }
        }
        .task(id: player.current?.artwork) {
            let track = player.current
            tint = await ArtworkTint.shared.tint(for: MusicArtwork.url(track?.artwork))?.color
                ?? musicTint(track?.albumKey ?? "")
        }
        .defaultFocus($focus, .play)
        .onAppear { keepAwake(player.playing) }
        .onChange(of: player.playing) { _, playing in keepAwake(playing) }
        .onDisappear { keepAwake(false) }
        .sheet(item: $player.passwordRequest) { request in
            SourcePasswordSheet(
                sourceName: request.sourceName, username: request.username, refused: request.refused,
                onSubmit: { password in Task { await player.submitPassword(password) } },
                onCancel: { player.passwordRequest = nil }
            )
        }
    }

    /// The system screensaver would cover this one while music plays.
    private func keepAwake(_ on: Bool) { UIApplication.shared.isIdleTimerDisabled = on }

    private func touched() {
        idle = false
        activity += 1
    }

    /// While the controls are away this has the focus: the first press only
    /// brings them back.
    private var wakeCatcher: some View {
        Button { wake() } label: { Color.clear.contentShape(Rectangle()) }
            .buttonStyle(InvisibleButtonStyle())
            .ignoresSafeArea()
            .focused($focus, equals: .wake)
            .onMoveCommand { _ in wake() }
            .onAppear { focus = .wake }
            .accessibilityIdentifier("now-playing-idle")
            .accessibilityLabel("Now playing")
    }

    private func wake() {
        touched()
        focus = .play
    }

    // MARK: Cover and controls

    private func main(_ track: MusicTrackInfo) -> some View {
        let size: CGFloat = idle && !showsSide ? 680 : 540
        return VStack(spacing: 0) {
            CoverArt(reference: track.artwork, seed: track.albumKey)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 50, y: 24)
                .scaleEffect(player.playing || reduceMotion ? 1 : 0.94)
                .animation(.spring(response: 0.5, dampingFraction: 0.8), value: player.playing)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(track.title)
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(p.text)
                    .accessibilityIdentifier("now-playing-title")
                Text([track.artist, track.album].compactMap { $0 }.joined(separator: " — "))
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(p.textMuted)
                    .accessibilityIdentifier("now-playing-artist")
            }
            .lineLimit(1)
            .padding(.top, 34)
            if let error = player.errorText {
                Text(error)
                    .font(.system(size: 24))
                    .foregroundStyle(p.accent2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                    .accessibilityIdentifier("now-playing-error")
            }
            if !idle {
                VStack(spacing: 26) {
                    MusicScrubber(clock: player.clock, format: track.format) { player.skip($0) }
                        .focused($focus, equals: .scrubber)
                    controls
                }
                .padding(.top, 26)
                .transition(.opacity)
            }
        }
        .frame(width: 760)
    }

    private var controls: some View {
        HStack(spacing: 18) {
            control(.shuffle, "shuffle", String(localized: "Shuffle"), on: player.queue.shuffled) { player.toggleShuffle() }
            control(.previous, "backward.fill", String(localized: "Previous")) { player.previous() }
            Button { player.playing ? player.pause() : player.resume() } label: {
                ZStack {
                    if player.buffering, player.playing {
                        ProgressView()
                    } else {
                        Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 42))
                    }
                }
            }
            .buttonStyle(RoundControlStyle(size: 104, on: true))
            .focused($focus, equals: .play)
            .accessibilityIdentifier("now-playing-play")
            .accessibilityLabel(player.playing ? "Pause" : "Listen")
            control(.next, "forward.fill", String(localized: "Next")) { player.next() }
            control(
                .repeatMode, player.queue.repeatMode == .one ? "repeat.1" : "repeat", String(localized: "Repeat"),
                on: player.queue.repeatMode != .off
            ) { player.cycleRepeat() }
            Spacer().frame(width: 12)
            control(.lyrics, "quote.bubble", String(localized: "Lyrics"), on: side == .lyrics && hasLyrics) {
                side = side == .lyrics ? nil : .lyrics
            }
            .disabled(!hasLyrics)
            control(.queue, "list.bullet", String(localized: "Queue"), on: side == .queue) {
                side = side == .queue ? (hasLyrics ? .lyrics : nil) : .queue
            }
        }
        .focusSection()
    }

    private func control(
        _ id: Control, _ symbol: String, _ label: String, on: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            activity += 1
        } label: {
            Image(systemName: symbol).font(.system(size: 30, weight: .semibold))
        }
        .buttonStyle(RoundControlStyle(size: 80, on: on))
        .focused($focus, equals: id)
        .accessibilityIdentifier("now-playing-\(id)")
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Right side

    @ViewBuilder
    private var sidePanel: some View {
        if side == .queue {
            QueuePanel { activity += 1 }
        } else {
            switch player.lyrics {
            case .loading, .none:
                ProgressView().frame(maxWidth: .infinity)
            case let .ready(lyrics) where lyrics.lines.isEmpty:
                PlainLyrics(text: lyrics.plain ?? "")
            case let .ready(lyrics):
                SyncedLyrics(lyrics: lyrics, clock: player.clock)
                    .id(player.current?.id)
            }
        }
    }
}

/// Moves its content slowly in a small loop while `active`.
private struct Drift<Content: View>: View {
    let active: Bool
    @ViewBuilder let content: Content
    @State private var started = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !active)) { time in
            let t = active ? time.date.timeIntervalSince(started) : 0
            content
                .offset(x: 34 * sin(t / 19), y: 22 * sin(t / 13))
        }
        .onChange(of: active) { _, _ in started = Date() }
    }
}

struct InvisibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// A round button of the player: `on` shows a mode that is turned on.
private struct RoundControlStyle: ButtonStyle {
    let size: CGFloat
    let on: Bool

    func makeBody(configuration: Configuration) -> some View { Circle_(configuration: configuration, size: size, on: on) }

    private struct Circle_: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let on: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let p = V2.palette
            configuration.label
                .foregroundStyle(focused ? p.focusLabel : on ? p.text : p.textMuted)
                .frame(width: size, height: size)
                .background(Circle().fill(focused ? p.focusFill : p.text.opacity(on ? 0.16 : 0)))
                .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.95 : focused ? 1.12 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 18, y: 10)
                .opacity(enabled ? 1 : 0.3)
                .animation(.spring(response: 0.28, dampingFraction: 0.75), value: focused)
        }
    }
}

/// The time bar. Focused, left and right move by 10 seconds.
private struct MusicScrubber: View {
    @ObservedObject var clock: MusicClock
    let format: String?
    let skip: (Int64) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let p = V2.palette
        VStack(spacing: 12) {
            Button {} label: {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(p.progressTrack)
                        Capsule().fill(focused ? p.focusFill : p.accent)
                            .frame(width: max(8, geo.size.width * clock.progress))
                    }
                }
                .frame(height: focused ? 16 : 8)
                .frame(height: 24)
            }
            .buttonStyle(InvisibleButtonStyle())
            .focused($focused)
            .onMoveCommand { direction in
                switch direction {
                case .left: skip(-MusicPlayer.seekStepMs)
                case .right: skip(MusicPlayer.seekStepMs)
                default: break
                }
            }
            .animation(.easeOut(duration: 0.15), value: focused)
            .accessibilityIdentifier("now-playing-scrubber")
            .accessibilityValue(TimeText.clock(UInt64(clock.positionMs)))
            HStack {
                Text(TimeText.clock(UInt64(max(0, clock.positionMs))))
                Spacer()
                if let format { Text(format).font(.system(size: 20, weight: .medium)) }
                Spacer()
                Text("−" + TimeText.clock(UInt64(max(0, clock.durationMs - clock.positionMs))))
            }
            .font(.system(size: 23, weight: .medium).monospacedDigit())
            .foregroundStyle(p.textMuted)
        }
    }
}

// MARK: - Lyrics

/// Lines that follow the song: the sung one is bright, its neighbours fade.
private struct SyncedLyrics: View {
    let lyrics: MusicLyrics
    @ObservedObject var clock: MusicClock
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = lyrics.line(at: clock.positionMs)
        ScrollViewReader { scroll in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 34) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        LyricLine(text: line.text, distance: current.map { index - $0 })
                            .id(index)
                            .accessibilityIdentifier(index == current ? "lyrics-current" : "lyrics-line")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The first and the last line can stand in the middle too.
                .padding(.vertical, 420)
            }
            .scrollDisabled(true)
            .mask(LinearGradient(
                stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                    .init(color: .black, location: 0.75), .init(color: .clear, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            ))
            .onAppear { scroll.scrollTo(current ?? 0, anchor: .center) }
            .onChange(of: current) { _, line in
                withAnimation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.9)) {
                    scroll.scrollTo(line ?? 0, anchor: .center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics")
    }
}

private struct LyricLine: View {
    let text: String
    /// Lines from the sung one; nil before the first.
    let distance: Int?

    var body: some View {
        let sung = distance == 0
        Text(text.isEmpty ? "♪" : text)
            .font(.system(size: 46, weight: .bold))
            .foregroundStyle(V2.palette.text)
            .opacity(sung ? 1 : max(0.16, 0.5 - 0.09 * Double(abs(distance ?? 1))))
            .scaleEffect(sung ? 1 : 0.94, anchor: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .animation(.easeOut(duration: 0.35), value: distance)
    }
}

/// Lyrics without times, read by scrolling with the remote.
private struct PlainLyrics: View {
    let text: String

    private var verses: [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 40) {
                ForEach(Array(verses.enumerated()), id: \.offset) { _, verse in Verse(text: verse) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 60)
        }
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics-plain")
    }

    private struct Verse: View {
        let text: String
        @FocusState private var focused: Bool

        var body: some View {
            Text(text)
                .font(.system(size: 34, weight: .semibold))
                .lineSpacing(10)
                .foregroundStyle(V2.palette.text.opacity(focused ? 1 : 0.65))
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusable()
                .focused($focused)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

// MARK: - Queue

/// What plays next. Select plays a track, a long press removes it.
private struct QueuePanel: View {
    let touched: () -> Void
    @EnvironmentObject private var player: MusicPlayer

    /// As many as anyone scrolls through.
    private static let limit = 200

    var body: some View {
        let next = player.queue.upNext
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Up Next")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(V2.palette.text)
                if let source = player.queue.source {
                    Text(source)
                        .font(.system(size: 25))
                        .foregroundStyle(V2.palette.textMuted)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 24)
            if next.isEmpty {
                Text("The queue ends here")
                    .font(.system(size: 27))
                    .foregroundStyle(V2.palette.textMuted)
                    .padding(.leading, 24)
            }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(next.prefix(Self.limit)) { entry in
                        if let track = player.track(entry) { row(entry, track) }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue")
    }

    private func row(_ entry: MusicQueue.Entry, _ track: MusicTrackInfo) -> some View {
        Button { player.play(entry: entry.id) } label: {
            QueueLine(track: track)
        }
        .buttonStyle(TrackRowStyle())
        .contextMenu {
            Button("Remove from queue", role: .destructive) {
                player.removeUpNext(id: entry.id)
                touched()
            }
        }
        .accessibilityIdentifier("queue-" + track.id)
        .accessibilityLabel([track.title, track.artist].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct QueueLine: View {
    let track: MusicTrackInfo
    @Environment(\.isFocused) private var focused

    var body: some View {
        let p = V2.palette
        HStack(spacing: 22) {
            CoverArt(reference: track.artwork, seed: track.albumKey)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(focused ? p.focusLabel : p.text)
                if let artist = track.artist {
                    Text(artist)
                        .font(.system(size: 22))
                        .foregroundStyle(focused ? p.focusLabel.opacity(0.7) : p.textMuted)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}
