// SPDX-License-Identifier: MPL-2.0
// MUS-016: the music audio profile, the Swift twin of `AudioProfile` in
// pa_player (clients/flutter/packages/pa_player/lib/src/engine/audio_profile.dart,
// MUS-002). Keep the two in step: same fields, defaults and mpv mapping.

import Foundation

/// Which ReplayGain value the engine applies (MUS-002).
public enum ReplayGainMode: String, Sendable, CaseIterable {
    /// No loudness normalisation.
    case off
    /// Per-track gain: every track at the same loudness (shuffle, mixes).
    case track
    /// Per-album gain: keeps the loudness differences inside an album.
    case album
    /// `album` while an album plays in order, `track` otherwise
    /// (resolved by `AudioProfile.resolved(albumKeys:shuffled:)`; mpv gets `track`).
    case auto
}

/// Audio-mode settings for music playback (research 02 §5.2, variant A:
/// libmpv in audio mode). The gain values come from the files' tags
/// (`REPLAYGAIN_*`, `R128_*` for Opus), read by libmpv itself.
///
/// The equalizer of the Dart profile (MUS-015) is not here yet.
public struct AudioProfile: Equatable, Sendable {
    /// Plays the next track without re-opening the audio output and decodes
    /// it ahead of time (`gapless-audio`, `prefetch-playlist`).
    public var gapless: Bool
    public var replayGain: ReplayGainMode
    /// Added to the ReplayGain value, dB (clamped to -15...15).
    public var preampDb: Double
    /// Lowers the gain so that `gain × peak` does not exceed full scale.
    public var preventClipping: Bool
    /// Gain for files without ReplayGain tags, dB (clamped to -200...60).
    public var fallbackDb: Double
    /// Exclusive output where mpv supports it (real bit-perfect output is MUS-009).
    public var exclusive: Bool

    public init(
        gapless: Bool = true,
        replayGain: ReplayGainMode = .auto,
        preampDb: Double = 0,
        preventClipping: Bool = true,
        fallbackDb: Double = 0,
        exclusive: Bool = false
    ) {
        self.gapless = gapless
        self.replayGain = replayGain
        self.preampDb = preampDb
        self.preventClipping = preventClipping
        self.fallbackDb = fallbackDb
        self.exclusive = exclusive
    }

    /// Replaces `.auto` by `.album` when the play order is one album in order
    /// (every key is the same non-empty album key: the album id, else the
    /// album title) and not shuffled, and by `.track` otherwise.
    public func resolved(albumKeys: [String?], shuffled: Bool) -> AudioProfile {
        guard replayGain == .auto else { return self }
        var copy = self
        copy.replayGain = !shuffled && Self.isSingleAlbum(albumKeys) ? .album : .track
        return copy
    }

    /// True when all keys are the same non-empty album key.
    public static func isSingleAlbum(_ albumKeys: [String?]) -> Bool {
        guard let first = albumKeys.first ?? nil, !first.isEmpty else { return false }
        return albumKeys.allSatisfy { $0 == first }
    }

    /// mpv properties (all of them can change while playing).
    public var mpvProperties: [String: String] {
        [
            "gapless-audio": gapless ? "yes" : "no",
            "prefetch-playlist": gapless ? "yes" : "no",
            "replaygain": {
                switch replayGain {
                case .off: return "no"
                case .track, .auto: return "track"
                case .album: return "album"
                }
            }(),
            "replaygain-preamp": Self.db(min(max(preampDb, -15), 15)),
            // mpv: "yes" *allows* clipping; "no" lowers the gain to avoid it.
            "replaygain-clip": preventClipping ? "no" : "yes",
            "replaygain-fallback": Self.db(min(max(fallbackDb, -200), 60)),
            "audio-exclusive": exclusive || Self.ownsSession ? "yes" : "no",
        ]
    }

    /// BUG-222: on iOS and tvOS «not exclusive» means an audio session
    /// shared with other apps, and the system shows no player for it.
    #if os(iOS) || os(tvOS)
    private static let ownsSession = true
    #else
    private static let ownsSession = false
    #endif

    /// Milliseconds as mpv takes a time: seconds with a point.
    static func seconds(_ ms: Int64) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(ms) / 1000)
    }

    static func db(_ value: Double) -> String {
        let text = String(format: "%.2f", value)
        return text == "-0.00" ? "0.00" : text
    }
}
