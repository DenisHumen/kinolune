// SPDX-License-Identifier: MPL-2.0
// TV-013: the engine under the music of the tvOS app. `MPVMusicEngine` is
// libmpv in audio mode (AlphaAudioKit, MUS-016): the queue is mpv's own
// playlist, so albums play without gaps. `SimulatedMusicEngine` plays
// nothing on a timer for UI tests; unit tests have their own fake.
import AlphaAudioKit
import Foundation

typealias MusicEngineStatus = AudioPlayer.Status

/// What ``MusicPlayer`` needs from an engine.
protocol MusicEngine: AnyObject {
    /// Called on any thread.
    var onStatus: (@Sendable (MusicEngineStatus) -> Void)? { get set }
    var status: MusicEngineStatus { get }
    func open(_ uris: [String], index: Int, startMs: Int64, play: Bool) throws
    /// Replaces the tracks after the current one, which becomes index 0.
    func replaceUpcoming(_ uris: [String]) throws
    func jump(to index: Int) throws
    func seek(toMs positionMs: Int64) throws
    func pause() throws
    func resume() throws
    func setRepeatOne(_ on: Bool) throws
    /// One album in order keeps its loudness differences (ReplayGain).
    func setAlbumOrder(_ album: Bool) throws
    func stop() throws
}

extension AudioPlayer: MusicEngine {
    func setAlbumOrder(_ album: Bool) throws {
        var next = profile
        next.replayGain = album ? .album : .track
        if next != profile { try apply(next) }
    }
}

enum MusicEngines {
    static func make() throws -> MusicEngine {
        // UI tests hear nothing unless they bring real files.
        if FixtureMusic.isActive, FixtureMusic.clips.isEmpty { return SimulatedMusicEngine() }
        return try AudioPlayer()
    }
}

/// A timer in place of the sound; a track lasts as long as its URI says
/// (`fixture://track?ms=…`).
final class SimulatedMusicEngine: MusicEngine {
    var onStatus: (@Sendable (MusicEngineStatus) -> Void)?
    private(set) var status = MusicEngineStatus() { didSet { if status != oldValue { onStatus?(status) } } }
    private var uris: [String] = []
    private var repeatOne = false
    private var timer: Timer?

    private func length(_ index: Int) -> Int64 {
        guard uris.indices.contains(index) else { return 0 }
        let query = URLComponents(string: uris[index])?.queryItems
        return query?.first { $0.name == "ms" }?.value.flatMap(Int64.init) ?? 180_000
    }

    private func start(_ index: Int, at positionMs: Int64 = 0) {
        var next = status
        next.currentIndex = index
        next.positionMs = positionMs
        next.durationMs = length(index)
        next.loaded = true
        next.ended = false
        status = next
    }

    func open(_ uris: [String], index: Int, startMs: Int64, play: Bool) throws {
        self.uris = uris
        var next = MusicEngineStatus()
        next.queue = status.queue + 1
        next.trackCount = uris.count
        next.paused = !play
        status = next
        start(index, at: startMs)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        guard !status.paused, !status.ended, let index = status.currentIndex else { return }
        if status.positionMs + 250 < status.durationMs {
            status.positionMs += 250
        } else if repeatOne {
            start(index)
        } else if index + 1 < uris.count {
            start(index + 1)
        } else {
            status.ended = true
        }
    }

    func replaceUpcoming(_ uris: [String]) throws {
        guard let index = status.currentIndex else { return }
        self.uris = [self.uris[index]] + uris
        var next = status
        next.currentIndex = 0
        next.trackCount = self.uris.count
        status = next
    }

    func jump(to index: Int) throws { start(index) }
    func seek(toMs positionMs: Int64) throws { status.positionMs = min(max(0, positionMs), status.durationMs) }
    func pause() throws { status.paused = true }
    func resume() throws { status.paused = false }
    func setRepeatOne(_ on: Bool) throws { repeatOne = on }
    func setAlbumOrder(_: Bool) throws {}

    func stop() throws {
        timer?.invalidate()
        uris = []
        var next = MusicEngineStatus()
        next.queue = status.queue + 1
        next.paused = true
        status = next
    }
}
