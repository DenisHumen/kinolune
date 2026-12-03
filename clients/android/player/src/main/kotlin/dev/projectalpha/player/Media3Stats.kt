// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import dev.projectalpha.core.AfrStatus
import dev.projectalpha.core.AudioPath
import dev.projectalpha.core.DynamicRange
import dev.projectalpha.core.PlaybackStats
import dev.projectalpha.core.SourceKind
import dev.projectalpha.display.DolbyVision
import dev.projectalpha.display.HdrType
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.roundToLong

/**
 * What [Media3Engine] measured for the stats overlay (PLAY-AND-010): Media3 formats, `DecoderCounters`, the
 * `BandwidthMeter` estimate and the display mode. Plain values, so [Media3Stats.build] is JVM-testable.
 */
internal data class Media3StatsInput(
    val engineVersion: String,
    val video: Format?,
    val audio: Format?,
    val uri: String?,
    val live: Boolean,
    val videoDecoder: String?,
    /** Late frames dropped on output (`onDroppedVideoFrames`), since the item opened. */
    val droppedFrames: Long,
    /** Input buffers the decoder dropped to catch up (`DecoderCounters.droppedInputBufferCount`), since open. */
    val decoderDroppedFrames: Long?,
    /** Bitstream (true) or PCM (false) as the `AudioTrack` was opened; null before the first audio. */
    val audioBitstream: Boolean?,
    /** Channels of the opened `AudioTrack` (bits of its channel mask). */
    val audioOutputChannels: Int?,
    val bufferedMs: Long,
    val bufferTargetMs: Long?,
    /** `BandwidthMeter.getBitrateEstimate()`, bits per second. */
    val networkBps: Long?,
    val stalls: Int,
    /** The display mode now (physical size and refresh rate). */
    val displayWidth: Int?,
    val displayHeight: Int?,
    val displayFps: Float?,
    /** The refresh rate when the item started to load: tells «switched» from «already matched». */
    val displayFpsAtOpen: Float?,
    /** HDR types the display takes; null when unknown. */
    val displayHdr: Set<HdrType>?,
    /** «Частота кадров» is off: the player leaves the display alone. */
    val afrOff: Boolean,
)

/** Media3 → `PlaybackStats` of the core (PLAY-010 model, ADR-0120). Pure functions, covered by JUnit. */
@OptIn(UnstableApi::class)
internal object Media3Stats {
    fun build(i: Media3StatsInput): PlaybackStats {
        val video = i.video
        val audio = i.audio
        val width = video?.width?.takeIf { it > 0 }
        val height = video?.height?.takeIf { it > 0 }
        val range = video?.let(::dynamicRange)
        val hdrStatic = if (range != null && range != DynamicRange.SDR) hdrStaticInfo(video) else null
        val hw = i.videoDecoder?.let(Media3Mapping::isHardwareDecoder)
        val source = sourceKind(i.uri, i.live)
        val videoFps = video?.frameRate?.takeIf { it.isFinite() && it > 0f }?.toDouble()
        val displayFps = i.displayFps?.takeIf { it.isFinite() && it > 0f }?.toDouble()
        val displaySize = if ((i.displayWidth ?: 0) > 0 && (i.displayHeight ?: 0) > 0) i.displayWidth to i.displayHeight else null
        val audioPath = audioPath(audio, i.audioBitstream)
        return PlaybackStats(
            videoCodec = Media3Mapping.codecName(video),
            audioCodec = Media3Mapping.codecName(audio),
            hwDecoding = hw,
            audioPassthrough = audio?.let { i.audioBitstream ?: false },
            droppedFrames = i.droppedFrames.coerceAtLeast(0).toULong(),
            bitrateBps = bitrate(video, audio)?.toULong(),
            bufferedMs = i.bufferedMs.coerceAtLeast(0).toULong(),
            engine = "Media3 ${i.engineVersion}",
            container = containerName(video ?: audio),
            videoProfile = video?.let(::videoProfile),
            videoWidth = width?.takeIf { height != null }?.toUInt(),
            videoHeight = height?.takeIf { width != null }?.toUInt(),
            videoFps = videoFps,
            videoBitDepth = video?.let(::bitDepth)?.toUByte(),
            dynamicRange = range,
            maxCll = hdrStatic?.first?.toUInt(),
            maxFall = hdrStatic?.second?.toUInt(),
            dvProfile = video?.let { DolbyVision.parseCodecs(it.codecs)?.profile }
                ?.takeIf { range?.isDolbyVision() == true }?.toUByte(),
            hwDecoder = i.videoDecoder?.takeIf { hw == true },
            decoderDroppedFrames = i.decoderDroppedFrames?.coerceAtLeast(0)?.toULong(),
            outputWidth = displaySize?.first?.toUInt(),
            outputHeight = displaySize?.second?.toUInt(),
            outputFps = displayFps,
            outputRange = range?.let { outputRange(it, i.displayHdr) },
            afr = video?.let { afr(i.afrOff, videoFps, displayFps, i.displayFpsAtOpen?.toDouble()) },
            audioPath = audioPath,
            audioChannels = audio?.channelCount?.takeIf { it > 0 }?.toUInt(),
            audioOutputChannels = i.audioOutputChannels?.takeIf { it > 0 && audio != null }?.toUInt(),
            audioSampleRate = audio?.sampleRate?.takeIf { it > 0 }?.toUInt(),
            source = source,
            // The meter measures network transfers only; a local file has no network speed.
            networkBps = i.networkBps?.takeIf { it > 0 && source != SourceKind.LOCAL }?.toULong(),
            bufferTargetMs = i.bufferTargetMs?.takeIf { it > 0 }?.toULong(),
            stalls = i.stalls.coerceAtLeast(0).toUInt(),
        )
    }

    /** Stream bitrate: video + audio when both are known, else whichever is. */
    fun bitrate(video: Format?, audio: Format?): Long? {
        val v = video?.bitrate?.takeIf { it > 0 }?.toLong()
        val a = audio?.bitrate?.takeIf { it > 0 }?.toLong()
        return if (v == null && a == null) null else (v ?: 0) + (a ?: 0)
    }

    /** Container in FFmpeg's spelling ("matroska", "mp4") from `Format.containerMimeType`. */
    fun containerName(format: Format?): String? {
        val mime = format?.containerMimeType ?: return null
        return when (mime) {
            MimeTypes.VIDEO_MP2T -> "mpegts"
            MimeTypes.VIDEO_PS -> "mpeg"
            MimeTypes.APPLICATION_M3U8 -> "hls"
            MimeTypes.APPLICATION_MPD -> "dash"
            // video/x-matroska, audio/webm, video/mp4… → matroska, webm, mp4.
            else -> mime.substringAfter('/').removePrefix("x-")
        }
    }

    private val AVC_PROFILES = mapOf(
        0x42 to "Baseline", 0x4D to "Main", 0x58 to "Extended", 0x64 to "High",
        0x6E to "High 10", 0x7A to "High 4:2:2", 0xF4 to "High 4:4:4",
    )
    private val AVC_8BIT = setOf("Baseline", "Main", "Extended", "High")
    private val HEVC_PROFILES = mapOf(1 to "Main", 2 to "Main 10", 3 to "Main Still Picture", 4 to "Main RExt")
    private val AV1_PROFILES = mapOf(0 to "Main", 1 to "High", 2 to "Professional")

    /** Codec profile from RFC 6381 `codecs` ("avc1.640028" → "High", "hvc1.2.4.L153" → "Main 10"). */
    fun videoProfile(format: Format): String? {
        val codecs = format.codecs?.split(',')?.map { it.trim() } ?: return null
        for (c in codecs) {
            val parts = c.split('.')
            if (parts.size < 2) continue
            when (parts[0].lowercase()) {
                "avc1", "avc3" -> parts[1].take(2).toIntOrNull(16)?.let { AVC_PROFILES[it] }?.let { return it }
                // `[A-C]?<profile_idc>`: the profile space letter is optional.
                "hvc1", "hev1" -> parts[1].trimStart('A', 'B', 'C', 'a', 'b', 'c').toIntOrNull()
                    ?.let { HEVC_PROFILES[it] }?.let { return it }
                "av01" -> parts[1].toIntOrNull()?.let { AV1_PROFILES[it] }?.let { return it }
                "vp09" -> parts[1].toIntOrNull()?.let { return "Profile $it" }
                "dvhe", "dvh1", "dvav", "dva1", "dav1" -> parts[1].toIntOrNull()?.let { return "Dolby Vision $it" }
            }
        }
        return null
    }

    /** Luma bit depth: `ColorInfo` when the container tells it, else a 10-bit profile, else 8 for 8-bit-only codecs. */
    fun bitDepth(format: Format): Int? {
        format.colorInfo?.lumaBitdepth?.takeIf { it != Format.NO_VALUE && it > 0 }?.let { return it }
        val profile = videoProfile(format)
        return when {
            profile == null -> null
            profile.contains("10") || profile.startsWith("Dolby Vision") -> 10
            format.sampleMimeType == MimeTypes.VIDEO_H264 && profile in AVC_8BIT -> 8
            format.sampleMimeType == MimeTypes.VIDEO_H265 && profile == "Main" -> 8
            else -> null
        }
    }

    /** Dynamic range of the input stream: DV by profile, else by color transfer; SDR when nothing says HDR. */
    fun dynamicRange(format: Format): DynamicRange {
        val dv = DolbyVision.parseCodecs(format.codecs)
        if (dv != null || format.sampleMimeType == MimeTypes.VIDEO_DOLBY_VISION) {
            when (dv?.profile) {
                5 -> return DynamicRange.DOLBY_VISION5
                7 -> return DynamicRange.DOLBY_VISION7
                8 -> return DynamicRange.DOLBY_VISION8
            }
            // Profiles 4, 9, 10 have no own value in the model: report what the base layer is.
        }
        return when (format.colorInfo?.colorTransfer) {
            C.COLOR_TRANSFER_ST2084 -> DynamicRange.HDR10
            C.COLOR_TRANSFER_HLG -> DynamicRange.HLG
            else -> DynamicRange.SDR
        }
    }

    /**
     * MaxCLL and MaxFALL (cd/m²) from Media3's `ColorInfo.hdrStaticInfo`: CTA-861.3 type 1 — a type byte, then 12
     * little-endian uint16 (primaries, white point, mastering luminance, MaxCLL, MaxFALL). Null when absent or zero.
     */
    fun hdrStaticInfo(format: Format): Pair<Int?, Int?>? {
        val bytes = format.colorInfo?.hdrStaticInfo ?: return null
        if (bytes.size < HDR_STATIC_INFO_SIZE || bytes[0].toInt() != 0) return null
        val b = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        val cll = (b.getShort(1 + 2 * 10).toInt() and 0xFFFF).takeIf { it > 0 }
        val fall = (b.getShort(1 + 2 * 11).toInt() and 0xFFFF).takeIf { it > 0 }
        return if (cll == null && fall == null) null else cll to fall
    }

    private const val HDR_STATIC_INFO_SIZE = 25

    /** What the TV gets: the stream's range if the display takes it, HDR10 for DV/HDR10+ on HDR10, else SDR. */
    fun outputRange(input: DynamicRange, display: Set<HdrType>?): DynamicRange? {
        if (input == DynamicRange.SDR) return DynamicRange.SDR
        display ?: return null
        val content = when (input) {
            DynamicRange.HDR10 -> HdrType.HDR10
            DynamicRange.HDR10_PLUS -> HdrType.HDR10_PLUS
            DynamicRange.HLG -> HdrType.HLG
            else -> HdrType.DOLBY_VISION
        }
        return when (DolbyVision.output(content, display)) {
            HdrType.DOLBY_VISION -> input
            HdrType.HDR10 -> DynamicRange.HDR10
            HdrType.HDR10_PLUS -> DynamicRange.HDR10_PLUS
            HdrType.HLG -> DynamicRange.HLG
            null -> DynamicRange.SDR
        }
    }

    /**
     * AFR: off by the setting; matched when the refresh rate is a whole multiple of the video's (24 on 24, 25 on 50,
     * 23.976 on 23.976); switched when it is matched now and was different when the item opened.
     */
    fun afr(off: Boolean, videoFps: Double?, displayFps: Double?, displayFpsAtOpen: Double?): AfrStatus? {
        if (off) return AfrStatus.OFF
        if (videoFps == null || displayFps == null) return null
        if (!fits(videoFps, displayFps)) return AfrStatus.UNSUPPORTED
        val changed = displayFpsAtOpen != null && abs(displayFpsAtOpen - displayFps) > FPS_TOLERANCE
        return if (changed) AfrStatus.SWITCHED else AfrStatus.MATCHED
    }

    /** [display] is a whole multiple of [video] within 0.1 % (59.94 vs 23.976 is not: judder). */
    fun fits(video: Double, display: Double): Boolean {
        val ratio = display / video
        val n = ratio.roundToLong()
        return n >= 1 && abs(ratio - n) / n < FPS_RELATIVE_TOLERANCE
    }

    private const val FPS_TOLERANCE = 0.01
    private const val FPS_RELATIVE_TOLERANCE = 0.001

    /** Passthrough for a bitstream, LPCM for a PCM source, else decoded; null before the `AudioTrack` opens. */
    fun audioPath(audio: Format?, bitstream: Boolean?): AudioPath? = when {
        audio == null || bitstream == null -> null
        bitstream -> AudioPath.PASSTHROUGH
        audio.sampleMimeType == MimeTypes.AUDIO_RAW -> AudioPath.LPCM
        else -> AudioPath.DECODED
    }

    /**
     * Where the bytes come from: the core's loopback proxy is a share (network), other HTTP is a media server,
     * `file:`/`content:` and plain paths are local; a live window (Twitch) is live.
     */
    fun sourceKind(uri: String?, live: Boolean): SourceKind? {
        if (live) return SourceKind.LIVE
        uri ?: return null
        val scheme = uri.substringBefore(':', "").lowercase()
        return when {
            scheme.isEmpty() || scheme == "file" || scheme == "content" || scheme == "android.resource" -> SourceKind.LOCAL
            scheme == "http" || scheme == "https" -> {
                val host = uri.substringAfter("://").substringBefore('/').substringBeforeLast(':').lowercase()
                if (host == "127.0.0.1" || host == "localhost" || host == "[::1]") SourceKind.NETWORK else SourceKind.SERVER
            }
            else -> SourceKind.NETWORK // smb:, sftp: … handed to Media3 directly
        }
    }

    private fun DynamicRange.isDolbyVision(): Boolean =
        this == DynamicRange.DOLBY_VISION5 || this == DynamicRange.DOLBY_VISION7 || this == DynamicRange.DOLBY_VISION8
}
