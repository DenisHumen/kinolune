// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-011: libmpv properties -> `PlaybackStats`, the same mapping as
// `mpv_stats.dart` of the Flutter app. Pure over a property getter, so it is
// tested without libmpv.

import Foundation
import PACore

struct MPVStats {
    /// Reads one property; nil when it is missing.
    let property: (String) -> String?

    private func text(_ name: String) -> String? {
        property(name).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func number(_ name: String) -> Double? {
        text(name).flatMap { Double($0) }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// A whole number above zero.
    private func count(_ name: String) -> UInt32? {
        number(name).flatMap { UInt32(exactly: $0.rounded()) }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// `drawsSDR`: the frames are drawn into 8-bit SDR pictures
    /// (`MPVSampleBufferRenderer`), whatever the film is.
    func read(videoCodec: String?, audioCodec: String?, bufferedMs: UInt64, source: SourceKind?,
              stalls: UInt32, drawsSDR: Bool) -> PlaybackStats {
        let hwdec = text("hwdec-current").flatMap { $0 == "no" ? nil : $0 }
        let profile = count("current-tracks/video/dolby-vision-profile").flatMap { UInt8(exactly: $0) }
        let range = Self.range(gamma: text("video-params/gamma"), dolbyVision: profile)
        let hdr = range != nil && range != .sdr
        let dolbyVision = range.map { [DynamicRange.dolbyVision5, .dolbyVision7, .dolbyVision8].contains($0) } ?? false
        let width = count("video-params/w"), height = count("video-params/h")
        let sized = width != nil && height != nil
        let outFormat = text("audio-out-params/format")
        let decoder = text("audio-codec-name") ?? audioCodec
        let passthrough = outFormat?.hasPrefix("spdif") ?? false
        var path: AudioPath?
        if passthrough {
            path = .passthrough
        } else if let decoder {
            path = decoder.hasPrefix("pcm") ? .lpcm : .decoded
        }
        var output = text("video-target-params/gamma").flatMap { Self.range(gamma: $0, dolbyVision: nil) }
        if drawsSDR { output = range == nil ? nil : .sdr }
        let network: UInt64? = source == .local ? nil : number("cache-speed").map { UInt64($0 * 8) }
        let decoderDropped: UInt64? = text("decoder-frame-drop-count").flatMap { UInt64($0) }
        let fps: Double? = number("container-fps") ?? number("estimated-vf-fps")
        let depth = Self.bitDepth(text("video-params/hw-pixelformat") ?? text("video-params/pixelformat"))
        return PlaybackStats(
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            hwDecoding: hwdec != nil,
            audioPassthrough: passthrough,
            droppedFrames: UInt64(count("frame-drop-count") ?? 0),
            bitrateBps: bitrate(),
            bufferedMs: bufferedMs,
            engine: Self.engine(text("mpv-version")),
            container: Self.container(text("file-format")),
            videoProfile: text("current-tracks/video/codec-profile"),
            videoWidth: sized ? width : nil,
            videoHeight: sized ? height : nil,
            videoFps: fps,
            videoBitDepth: depth,
            dynamicRange: range,
            maxCll: hdr ? count("video-params/max-cll") : nil,
            maxFall: hdr ? count("video-params/max-fall") : nil,
            dvProfile: dolbyVision ? profile : nil,
            hwDecoder: hwdec,
            decoderDroppedFrames: decoderDropped,
            outputRange: output,
            audioPath: path,
            audioChannels: count("audio-params/channel-count"),
            audioOutputChannels: count("audio-out-params/channel-count"),
            audioSampleRate: count("audio-params/samplerate"),
            source: source,
            networkBps: network,
            stalls: stalls
        )
    }

    /// The decoders' own numbers count after the first second: until then they
    /// are the size of the first packets (QA-007). Else the size of the file
    /// over its duration.
    private func bitrate() -> UInt64? {
        let measured = (number("video-bitrate") ?? 0) + (number("audio-bitrate") ?? 0)
        if measured > 0, (number("time-pos") ?? 0) >= 1 { return UInt64(measured) }
        guard let size = number("file-size"), let duration = number("duration") else { return nil }
        return UInt64(size * 8 / duration)
    }

    /// Files on this device; everything else comes over the network, also
    /// what the core reads from a source for the player.
    static func source(uri: String) -> SourceKind {
        let first = MPVEDL.parts(of: uri)?.first ?? uri
        return !first.contains("://") || first.lowercased().hasPrefix("file://") ? .local : .network
    }

    /// "mpv v0.40.0" becomes "libmpv 0.40.0".
    static func engine(_ version: String?) -> String {
        guard var version, !version.isEmpty else { return "libmpv" }
        if version.hasPrefix("mpv ") { version.removeFirst(4) }
        if version.hasPrefix("v") { version.removeFirst() }
        return "libmpv \(version)"
    }

    /// The names of the other Apple engines: "mkv", "mp4".
    static func container(_ format: String?) -> String? {
        switch format?.split(separator: ",").first.map(String.init) {
        case "matroska": return "mkv"
        case "mov": return "mp4"
        case let other: return other
        }
    }

    /// Bits per component of a pixel format: 10 for `yuv420p10` and `p010`,
    /// 8 for `nv12`.
    static func bitDepth(_ format: String?) -> UInt8? {
        guard var name = format?.lowercased(), !name.hasPrefix("videotoolbox") else { return nil }
        if name.hasSuffix("le") || name.hasSuffix("be") { name.removeLast(2) }
        // p010, p210, p016.
        if name.count == 4, name.hasPrefix("p"), let packed = UInt8(name.suffix(2)) { return packed }
        guard let p = name.lastIndex(of: "p"), let bits = UInt8(name[name.index(after: p)...]) else { return 8 }
        return (9 ... 16).contains(bits) ? bits : 8
    }

    static func range(gamma: String?, dolbyVision: UInt8?) -> DynamicRange? {
        switch dolbyVision {
        case 5: return .dolbyVision5
        case 7: return .dolbyVision7
        case 8: return .dolbyVision8
        default: break
        }
        switch gamma?.lowercased() {
        case nil: return nil
        case "pq": return .hdr10
        case "hlg": return .hlg
        default: return .sdr
        }
    }
}
