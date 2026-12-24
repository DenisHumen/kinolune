// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-014: the statistics for a Flutter interface.

import Foundation
import PACore

public extension PlaybackStats {
    /// The keys and words of `pa_playback::PlaybackStats` in JSON; unknown
    /// values are left out.
    var jsonObject: [String: Any] {
        var map: [String: Any] = ["dropped_frames": droppedFrames, "buffered_ms": bufferedMs]
        map["video_codec"] = videoCodec
        map["audio_codec"] = audioCodec
        map["hw_decoding"] = hwDecoding
        map["audio_passthrough"] = audioPassthrough
        map["bitrate_bps"] = bitrateBps
        map["engine"] = engine
        map["container"] = container
        map["video_profile"] = videoProfile
        map["video_width"] = videoWidth
        map["video_height"] = videoHeight
        map["video_fps"] = videoFps
        map["video_bit_depth"] = videoBitDepth
        map["dynamic_range"] = dynamicRange.map(Self.word)
        map["max_cll"] = maxCll
        map["max_fall"] = maxFall
        map["dv_profile"] = dvProfile
        map["dv_fel_lost"] = dvFelLost
        map["hw_decoder"] = hwDecoder
        map["decoder_dropped_frames"] = decoderDroppedFrames
        map["output_width"] = outputWidth
        map["output_height"] = outputHeight
        map["output_fps"] = outputFps
        map["output_range"] = outputRange.map(Self.word)
        map["audio_path"] = audioPath.map(Self.word)
        map["audio_channels"] = audioChannels
        map["audio_output_channels"] = audioOutputChannels
        map["audio_sample_rate"] = audioSampleRate
        map["source"] = source.map(Self.word)
        map["network_bps"] = networkBps
        map["buffer_target_ms"] = bufferTargetMs
        map["stalls"] = stalls
        return map
    }

    private static func word(_ range: DynamicRange) -> String {
        switch range {
        case .sdr: return "sdr"
        case .hdr10: return "hdr10"
        case .hdr10Plus: return "hdr10_plus"
        case .hlg: return "hlg"
        case .dolbyVision5: return "dolby_vision5"
        case .dolbyVision7: return "dolby_vision7"
        case .dolbyVision8: return "dolby_vision8"
        }
    }

    private static func word(_ path: AudioPath) -> String {
        switch path {
        case .passthrough: return "passthrough"
        case .decoded: return "decoded"
        case .lpcm: return "lpcm"
        }
    }

    private static func word(_ source: SourceKind) -> String {
        switch source {
        case .local: return "local"
        case .network: return "network"
        case .server: return "server"
        case .live: return "live"
        }
    }
}
