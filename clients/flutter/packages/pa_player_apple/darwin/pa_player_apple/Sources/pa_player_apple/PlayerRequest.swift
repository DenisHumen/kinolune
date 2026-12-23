// SPDX-License-Identifier: MPL-2.0

import AlphaPlayerKit
import Foundation
import PACore

/// The `open` request from Dart (`PaPlayerApple.open`): the contract's
/// `OpenRequest` plus what the system media controls show per item.
struct PlayerRequest {
    var open: OpenRequest
    var nowPlaying: [NowPlayingItem]
    /// The user's setting: our own engine (beta) may play this.
    var ownEngine: Bool
    /// What is known about the first file (`EngineChoice.swift`).
    var facts: AppleMediaFacts

    /// `nil` when the JSON is not a request with at least one item.
    init?(json: String) {
        guard let data = json.data(using: .utf8),
              let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawItems = map["items"] as? [[String: Any]], !rawItems.isEmpty else { return nil }
        var sources: [MediaSource] = []
        var nowPlaying: [NowPlayingItem] = []
        for raw in rawItems {
            guard let uri = raw["uri"] as? String, !uri.isEmpty else { return nil }
            let title = raw["title"] as? String
            sources.append(MediaSource(uri: uri, title: title))
            nowPlaying.append(NowPlayingItem(
                title: title,
                subtitle: raw["subtitle"] as? String,
                artworkPath: raw["artwork"] as? String
            ))
        }
        let index = (map["index"] as? NSNumber)?.intValue ?? 0
        let start = (map["start_position_ms"] as? NSNumber)?.int64Value ?? 0
        guard index >= 0, index < sources.count, start >= 0 else { return nil }
        open = OpenRequest(
            items: sources,
            index: UInt32(index),
            startPositionMs: UInt64(start),
            play: (map["play"] as? Bool) ?? true
        )
        self.nowPlaying = nowPlaying
        ownEngine = (map["own_engine"] as? Bool) ?? false
        facts = Self.facts(of: rawItems[index])
    }
}

extension EngineError {
    /// Error code for Dart, as on Android (`invalid_state`, `closed`…).
    var code: String {
        switch self {
        case .InvalidState: return "invalid_state"
        case .InvalidArgument: return "invalid_argument"
        case .Unsupported: return "unsupported"
        case .Source: return "source"
        case .Decoder: return "decoder"
        case .Closed: return "closed"
        case .Internal: return "internal"
        }
    }
}

extension PlaybackStats {
    /// JSON of the stats overlay (same keys as `PlaybackStats` of the core).
    var json: String {
        var map: [String: Any] = [
            "dropped_frames": droppedFrames,
            "buffered_ms": bufferedMs,
        ]
        map["video_codec"] = videoCodec
        map["audio_codec"] = audioCodec
        map["hw_decoding"] = hwDecoding
        map["audio_passthrough"] = audioPassthrough
        map["bitrate_bps"] = bitrateBps
        map["engine"] = engine
        map["container"] = container
        map["video_width"] = videoWidth
        map["video_height"] = videoHeight
        map["video_fps"] = videoFps
        guard let data = try? JSONSerialization.data(withJSONObject: map),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
