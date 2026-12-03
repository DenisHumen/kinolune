// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player.flutter

import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaCodecList
import dev.projectalpha.core.selectAndroidEngine
import org.json.JSONObject

/**
 * Auto on Android (PLAY-AND-007, ADR-0017): Media3 or the libmpv fallback for a file of the library, decided by the
 * core's capability matrix (`pa_playback::select_for_file`) before Media3 is started, so AVI, WMV and the like go
 * straight to libmpv instead of failing in Media3 first.
 *
 * The matrix is refined by this device: a video codec without a `MediaCodec` decoder (MPEG-2 on most phones, AV1 on
 * older ones) is taken out of Media3's list.
 */
object EngineChooser {
    /**
     * [factsJson] is a `pa_playback::ProbeFacts` (`container`, `video_codec`, `hdr`, `audio_formats`, `file_name`).
     * Returns the core's answer: `{"engine": "media3" | "mpv" | null, "evaluations": [...]}`.
     */
    fun choose(context: Context, factsJson: String): String {
        val codec = runCatching { JSONObject(factsJson).optString("video_codec", "") }.getOrDefault("")
        val missing = if (codec.isNotEmpty() && !hasDecoder(codec)) listOf(codec) else emptyList()
        val tv = context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        return selectAndroidEngine(factsJson, tv, missing)
    }

    /** MIME type of an FFmpeg video codec name that Media3 decodes through `MediaCodec`, or null. */
    fun mimeOf(ffmpegCodec: String): String? = when (ffmpegCodec.lowercase()) {
        "h264" -> "video/avc"
        "hevc", "h265" -> "video/hevc"
        "av1" -> "video/av01"
        "vp9" -> "video/x-vnd.on2.vp9"
        "vp8" -> "video/x-vnd.on2.vp8"
        "mpeg2video" -> "video/mpeg2"
        "mpeg4" -> "video/mp4v-es"
        else -> null
    }

    /** Whether the device decodes [ffmpegCodec]; true for codecs Media3 does not take anyway (the matrix decides). */
    private fun hasDecoder(ffmpegCodec: String): Boolean {
        val mime = mimeOf(ffmpegCodec) ?: return true
        return decoders.contains(mime)
    }

    private val decoders: Set<String> by lazy {
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            .filter { !it.isEncoder }
            .flatMap { it.supportedTypes.map(String::lowercase) }
            .toSet()
    }
}
