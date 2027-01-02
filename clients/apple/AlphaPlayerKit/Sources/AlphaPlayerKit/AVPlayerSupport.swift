// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-002: the parts of the AVPlayer engine that need no Apple
// framework — codec names, Dolby Vision configuration records, track ids,
// the rate and volume rules. Tested on Linux too (scripts/linux-dev-test.sh).

import Foundation
import PACore

/// Names of AVFoundation media types in the spelling of the core
/// (`Track.codec`, `PlaybackStats`: FFmpeg codec names).
enum AVMediaNames {
    /// Four-character code of a `FourCharCode` (`0x61766331` → `avc1`).
    static func fourCC(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        let printable = bytes.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
        return printable ? String(decoding: bytes, as: UTF8.self) : String(format: "0x%08x", code)
    }

    /// FFmpeg codec name of a sample entry / media subtype; `nil` if unknown.
    static func codec(fourCC: String) -> String? {
        switch fourCC {
        // Video. Dolby Vision sample entries carry the codec of their base.
        case "avc1", "avc2", "avc3", "avc4", "dvav", "dva1": return "h264"
        case "hvc1", "hev1", "dvh1", "dvhe": return "hevc"
        case "av01", "dav1": return "av1"
        case "vp09": return "vp9"
        case "vp08": return "vp8"
        case "mp4v": return "mpeg4"
        case "apch", "apcn", "apcs", "apco", "ap4h", "ap4x", "aprn", "aprh": return "prores"
        case "jpeg", "mjpa": return "mjpeg"
        // Audio.
        case "mp4a", "aac ": return "aac"
        case ".mp3", "mp3 ": return "mp3"
        case "ac-3": return "ac3"
        case "ec-3", "ec+3": return "eac3"
        case "alac": return "alac"
        case "fLaC", "flac": return "flac"
        case "opus", "Opus": return "opus"
        case "lpcm", "sowt", "twos", "in24", "in32", "fl32", "fl64", "raw ": return "pcm"
        case "ac-4": return "ac4"
        // Subtitles and captions.
        case "wvtt": return "webvtt"
        case "tx3g", "text": return "mov_text"
        case "c608": return "eia_608"
        case "c708": return "eia_708"
        case "stpp": return "ttml"
        default: return nil
        }
    }

    /// Sample entries that are Dolby Vision streams.
    static func isDolbyVision(fourCC: String) -> Bool {
        ["dvav", "dva1", "dvh1", "dvhe", "dav1"].contains(fourCC)
    }

    /// Container name ("mp4", "mov", "hls") from the source URI, for the
    /// stats overlay; `nil` if the URI does not say.
    static func container(uri: String) -> String? {
        let url = URL(string: uri) ?? URL(fileURLWithPath: uri)
        switch url.pathExtension.lowercased() {
        case "m3u8", "m3u": return "hls"
        case "mp4", "m4v", "m4a": return "mp4"
        case "mov", "qt": return "mov"
        case "ts", "m2ts", "mts": return "mpegts"
        default: return nil
        }
    }
}

/// Transfer function of a video format description, reduced to what the
/// dynamic range needs.
enum VideoTransfer: Equatable {
    case sdr
    /// SMPTE ST 2084 (PQ): HDR10, HDR10+, Dolby Vision 5/7/8.1.
    case pq
    /// ARIB STD-B67 (HLG), also Dolby Vision 8.4.
    case hlg
}

/// The Dolby Vision decoder configuration record (`dvcC`, `dvvC`, `dvwC`
/// box payload, ETSI TS 103 572 / Dolby "Dolby Vision streams within the
/// ISO base media file format").
struct DolbyVisionConfiguration: Equatable {
    var versionMajor: UInt8
    var versionMinor: UInt8
    var profile: UInt8
    var level: UInt8
    var rpuPresent: Bool
    var enhancementLayerPresent: Bool
    var baseLayerPresent: Bool
    /// `dv_bl_signal_compatibility_id`: 0 none (profile 5), 1 HDR10,
    /// 2 SDR, 4 HLG, 6 Blu-ray HDR10.
    var compatibilityID: UInt8

    /// Reads the record; at least 5 bytes are needed.
    init?(record: [UInt8]) {
        guard record.count >= 5 else { return nil }
        versionMajor = record[0]
        versionMinor = record[1]
        // dv_profile (7) | dv_level (6) | rpu (1) | el (1) | bl (1)
        let bits = UInt16(record[2]) << 8 | UInt16(record[3])
        profile = UInt8(bits >> 9)
        level = UInt8((bits >> 3) & 0x3F)
        rpuPresent = bits & 0x4 != 0
        enhancementLayerPresent = bits & 0x2 != 0
        baseLayerPresent = bits & 0x1 != 0
        compatibilityID = record[4] >> 4
    }

    /// How the core classifies the stream. Profile 7 stays 7 (BL + EL);
    /// profiles with a compatible base layer (8, 9, 10.x) count as 8;
    /// IPTPQc2 without a fallback (5, 10.0) as 5.
    var dynamicRange: DynamicRange {
        switch profile {
        case 5: return .dolbyVision5
        case 7: return .dolbyVision7
        case 10 where compatibilityID == 0: return .dolbyVision5
        default: return .dolbyVision8
        }
    }
}

enum AVDynamicRange {
    /// Dynamic range of a video track from its transfer function and its
    /// Dolby Vision configuration (`nil` if the track has none).
    /// A Dolby Vision sample entry without a readable record counts as
    /// profile 8, the common streaming case.
    static func classify(transfer: VideoTransfer, dolbyVision: DolbyVisionConfiguration?,
                         dolbyVisionSampleEntry: Bool) -> DynamicRange {
        if let dolbyVision { return dolbyVision.dynamicRange }
        if dolbyVisionSampleEntry { return .dolbyVision8 }
        switch transfer {
        case .sdr: return .sdr
        case .pq: return .hdr10
        case .hlg: return .hlg
        }
    }
}

/// Track ids of `AVPlayerEngine`, stable while an item is open: the index
/// in the audible (`a`) or legible (`s`) list of the item, or the index of
/// a sidecar file (`x`).
enum AVTrackID: Equatable {
    case audio(Int)
    case subtitle(Int)
    case sidecar(Int)

    var string: String {
        switch self {
        case let .audio(i): return "a\(i)"
        case let .subtitle(i): return "s\(i)"
        case let .sidecar(i): return "x\(i)"
        }
    }

    init?(_ string: String) {
        guard let prefix = string.first, let index = Int(string.dropFirst()), index >= 0,
              String(index) == string.dropFirst()
        else { return nil }
        switch prefix {
        case "a": self = .audio(index)
        case "s": self = .subtitle(index)
        case "x": self = .sidecar(index)
        default: return nil
        }
    }
}

/// Rate and volume rules of the contract as AVPlayer applies them.
enum AVPlaybackRules {
    /// AVPlayer plays every item at 0.5…2× with pitch correction; faster
    /// needs `canPlayFastForward` and drops audio, so it is not offered.
    static let maxRate = 2.0

    /// Validates a rate (`set_rate`): `InvalidArgument` for zero, negative
    /// or non-finite, `Unsupported` above `maxRate`.
    static func checkRate(_ rate: Double) throws {
        guard rate.isFinite, rate > 0 else {
            throw EngineError.InvalidArgument(details: "rate \(rate)")
        }
        guard rate <= maxRate else {
            throw EngineError.Unsupported(details: "rate \(rate) above \(maxRate)")
        }
    }

    /// The volume AVPlayer applies, in percent: no boost, so anything above
    /// 100 % is clamped (the contract allows that and the engine reports it).
    static func appliedVolume(_ volume: Double) throws -> Double {
        guard volume.isFinite, volume >= 0 else {
            throw EngineError.InvalidArgument(details: "volume \(volume)")
        }
        return min(volume, 100)
    }

    /// Milliseconds from seconds; 0 for negative, NaN or infinite (live).
    static func milliseconds(_ seconds: Double) -> UInt64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt64((seconds * 1000).rounded())
    }

    /// End of the buffered range that contains `positionMs` (ranges in ms),
    /// at least the position, at most the duration.
    static func bufferedEnd(positionMs: UInt64, ranges: [(startMs: UInt64, endMs: UInt64)], durationMs: UInt64) -> UInt64 {
        // A small gap before the range still counts: AVPlayer reports the
        // range from the next sync sample after a seek.
        let slack: UInt64 = 500
        var end = positionMs
        for range in ranges where range.startMs <= positionMs + slack && positionMs <= range.endMs {
            end = max(end, range.endMs)
        }
        return durationMs > 0 ? min(end, durationMs) : end
    }
}

/// AVPlayer does not say that its server is gone: it waits, asks less and less
/// often, then not at all. Nothing that arrives for so long means it is lost
/// (BUG-808); over a slow link something still comes.
struct ArrivalWatch {
    static let silence: TimeInterval = 30

    private var end = -1.0
    private var since: Date?

    /// `end`: how many seconds of the film are there. True: give up.
    mutating func lost(waiting: Bool, end: Double, now: Date) -> Bool {
        guard waiting, end == self.end, let since else {
            self.end = end
            self.since = now
            return false
        }
        return now.timeIntervalSince(since) >= Self.silence
    }
}
