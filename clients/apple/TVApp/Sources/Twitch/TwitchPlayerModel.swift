// SPDX-License-Identifier: MPL-2.0
// TV-012: playing a live stream or a recording, with its chat. The address
// is HLS, the native format of Apple TV, so AVPlayer plays it. The chat of
// a recording follows the playhead; the live one comes as it is written.
import AVFoundation
import Foundation
import PACore

/// The last lines of a chat, oldest first.
@MainActor
final class TwitchChatModel: ObservableObject {
    /// More than fit on the screen.
    static let limit = 80

    @Published private(set) var lines: [TwitchChatLine] = []
    @Published private(set) var connected = false
    /// Why there is no chat.
    @Published private(set) var note: String?
    private var chat: TwitchChat?

    private final class Listener: TwitchChatListener, @unchecked Sendable {
        let receive: @Sendable ([TwitchChatEvent]) -> Void
        init(_ receive: @escaping @Sendable ([TwitchChatEvent]) -> Void) { self.receive = receive }
        func onEvents(events: [TwitchChatEvent]) { receive(events) }
    }

    func join(_ login: String, twitch: TwitchBrowsing) async {
        close()
        let listener = Listener { [weak self] events in
            Task { @MainActor in self?.apply(events) }
        }
        do {
            let joined = try await Task.detached { try twitch.liveChat(login: login, listener: listener) }.value
            if Task.isCancelled { joined.leave() } else { chat = joined }
        } catch {
            note = TwitchError.message(error)
        }
    }

    func apply(_ events: [TwitchChatEvent]) {
        for event in events {
            switch event {
            case let .line(line): lines.append(line)
            case let .removed(id): lines.removeAll { $0.id == id }
            case let .userRemoved(userID): lines.removeAll { $0.userId == userID }
            case .cleared: lines = []
            case let .connected(on): connected = on
            }
        }
        if lines.count > Self.limit { lines.removeFirst(lines.count - Self.limit) }
    }

    /// The chat of a recording at the playhead.
    func show(_ lines: [TwitchChatLine]) {
        connected = true
        self.lines = lines.suffix(Self.limit)
    }

    func fail(_ text: String) { note = text }

    func close() {
        chat?.leave()
        chat = nil
        lines = []
        connected = false
        note = nil
    }
}

@MainActor
final class TwitchPlayerModel: ObservableObject {
    enum Phase: Equatable {
        case opening
        case playing
        case failed(String)
    }

    static let skipMs: Int64 = 10000
    static let saveEvery: TimeInterval = 10
    /// How far back the chat of a recording is shown after a jump.
    static let replayWindowMs: UInt64 = 120_000

    let target: TwitchPlayTarget
    let twitch: TwitchBrowsing
    let player = AVPlayer()
    let chat = TwitchChatModel()
    @Published private(set) var phase: Phase = .opening
    @Published private(set) var paused = false
    @Published private(set) var buffering = true
    @Published private(set) var positionMs: UInt64 = 0
    @Published private(set) var qualities: [TwitchQuality] = []
    @Published private(set) var quality: TwitchQuality?
    @Published private(set) var chapters: [TwitchChapter] = []

    private var observers: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var itemObservers: [NSObjectProtocol] = []
    private var replay: TwitchReplaying?
    private var replayTask: Task<Void, Never>?
    private var lastSave = Date.distantPast
    private var stopped = false

    init(target: TwitchPlayTarget, twitch: TwitchBrowsing) {
        self.target = target
        self.twitch = twitch
        if case let .video(video, _) = target { positionMs = video.positionMs }
    }

    private var video: TwitchVideo? {
        if case let .video(video, _) = target { video } else { nil }
    }

    var durationMs: UInt64 { video?.durationMs ?? 0 }

    /// The category at the playhead.
    var chapter: TwitchChapter? { chapters.last { $0.startMs <= positionMs } }

    // MARK: Start and stop

    func start() async {
        let twitch = twitch, target = target
        phase = .opening
        do {
            let found = try await Task.detached(priority: .userInitiated) { try twitch.play(target) }.value
            guard !stopped else { return }
            qualities = found
            guard let best = found.first(where: { !$0.audioOnly }) ?? found.first else {
                throw TwitchError.Unavailable(code: "unavailable", details: "")
            }
            observe()
            open(best)
            phase = .playing
        } catch {
            if !stopped { phase = .failed(TwitchError.message(error)) }
            return
        }
        await startChat()
    }

    private func startChat() async {
        guard let video else { return await chat.join(target.channel.login, twitch: twitch) }
        let twitch = twitch
        chapters = await Task.detached { (try? twitch.chapters(videoID: video.id)) ?? [] }.value
        do {
            replay = try await Task.detached { try twitch.videoChat(videoID: video.id) }.value
        } catch {
            chat.fail(String(localized: "The chat of this recording is not available."))
        }
    }

    private func open(_ quality: TwitchQuality) {
        self.quality = quality
        guard let url = URL(string: quality.url) else {
            phase = .failed(String(localized: "This broadcast is not available now."))
            return
        }
        let item = AVPlayerItem(url: url)
        itemObservers.forEach(NotificationCenter.default.removeObserver)
        itemObservers = [
            NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.ended(failed: true) } },
            NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.ended(failed: false) } },
        ]
        player.replaceCurrentItem(with: item)
        if video != nil, positionMs > 0 { seek(to: positionMs) }
        if !paused {
            VideoAudioSession.activate()
            player.play()
        }
    }

    private func observe() {
        guard observers.isEmpty else { return }
        observers = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                Task { @MainActor in self?.buffering = waiting }
            },
            player.observe(\.currentItem?.status) { [weak self] player, _ in
                guard player.currentItem?.status == .failed else { return }
                Task { @MainActor in self?.ended(failed: true) }
            },
        ]
        let step = CMTime(seconds: 1, preferredTimescale: 10)
        timeObserver = player.addPeriodicTimeObserver(forInterval: step, queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
    }

    private func tick(_ time: CMTime) {
        guard let video, time.isNumeric, !stopped else { return }
        positionMs = UInt64(max(0, time.seconds) * 1000)
        updateReplay()
        if Date().timeIntervalSince(lastSave) >= Self.saveEvery, player.rate > 0 { save(video) }
    }

    private func save(_ video: TwitchVideo) {
        guard positionMs > 0 else { return }
        lastSave = Date()
        let twitch = twitch, at = positionMs
        Task.detached(priority: .utility) { twitch.saveProgress(videoID: video.id, positionMs: at, durationMs: video.durationMs) }
    }

    /// One question at a time: the next tick asks again.
    private func updateReplay() {
        guard let replay, replayTask == nil else { return }
        let at = positionMs
        replayTask = Task {
            let found = await Task.detached { try? replay.lines(atMs: at, windowMs: Self.replayWindowMs) }.value
            if let found, !stopped { chat.show(found.map(\.line)) }
            replayTask = nil
        }
    }

    private func ended(failed: Bool) {
        guard !stopped, phase == .playing else { return }
        if let video { save(video) }
        player.pause()
        phase = .failed(
            !failed && !target.isLive ? String(localized: "The recording is over.")
                : target.isLive ? String(localized: "The broadcast is over or was interrupted.")
                : String(localized: "This broadcast is not available now.")
        )
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if let video, phase == .playing { save(video) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observers = []
        itemObservers.forEach(NotificationCenter.default.removeObserver)
        itemObservers = []
        player.replaceCurrentItem(with: nil)
        replayTask?.cancel()
        chat.close()
    }

    // MARK: Transport

    func togglePause() {
        guard phase == .playing else { return }
        paused.toggle()
        if paused {
            player.pause()
            if let video { save(video) }
        } else {
            // A live stream goes on from now, not from where it was paused.
            if target.isLive, let end = player.currentItem?.seekableTimeRanges.last?.timeRangeValue.end, end.isNumeric {
                player.seek(to: end)
            }
            VideoAudioSession.activate()
            player.play()
        }
    }

    func enterBackground() {
        // Twitch has not answered yet: the broadcast opens paused.
        if phase == .opening { paused = true } else if !paused { togglePause() }
    }

    func skip(_ stepMs: Int64) {
        guard video != nil, phase == .playing else { return }
        seek(to: UInt64(max(0, min(Int64(durationMs), Int64(positionMs) + stepMs))))
    }

    private func seek(to ms: UInt64) {
        positionMs = ms
        player.seek(to: CMTime(value: Int64(ms), timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The start of the next or the previous category.
    func skipChapter(forward: Bool) {
        let at = positionMs
        let to = forward ? chapters.first { $0.startMs > at } : chapters.last { $0.startMs + 5000 < at }
        if let to { seek(to: to.startMs) }
    }

    func choose(_ quality: TwitchQuality) {
        if quality != self.quality { open(quality) }
    }
}
