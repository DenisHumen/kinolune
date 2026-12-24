// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-011: the statistics of our own engine that come from the headers
// of the film, the buffer and the system.

#if canImport(AVFoundation)
import PACore
import PAFFmpeg

extension PlaybackStats {
    /// `dropped`: frames the renderer dropped. `network`: the film is not a
    /// file of this device.
    func completed(with video: PAFFStream?, dropped: UInt64, network: Bool) -> PlaybackStats {
        var stats = self
        stats.droppedFrames = dropped
        stats.bufferTargetMs = UInt64(SampleBufferDemuxer.aheadUs / 1000)
        if network { stats.source = .network }
        if let video {
            stats.videoProfile = VideoStreamFacts.profileName(codec: stats.videoCodec, profile: Int(video.profile))
            stats.videoBitDepth = video.bit_depth > 0 ? UInt8(exactly: video.bit_depth) : nil
            if video.has_light_level, let range = stats.dynamicRange, range != .sdr {
                let levels = VideoStreamFacts.lightLevel([
                    video.light_level.0, video.light_level.1, video.light_level.2, video.light_level.3,
                ])
                stats.maxCll = levels.maxCLL
                stats.maxFall = levels.maxFALL
            }
        }
        return stats.withDisplay(systemToneMaps: true)
    }
}
#endif
