// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import androidx.media3.exoplayer.analytics.AnalyticsListener
import dev.projectalpha.audio.AudioOutputMode
import dev.projectalpha.core.MediaSource
import dev.projectalpha.core.OpenRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.Parameterized
import java.util.Collections

/**
 * PLAY-AND-004 (ADR-0163): a device without a TrueHD or DTS decoder (the emulator, most phones) plays both through
 * the Media3 FFmpeg extension built from our LGPL FFmpeg (`tools/media3-ffmpeg`, `-PpaFfmpegExtDir`) — decoded to
 * PCM, in «Авто» (no HDMI receiver to pass the bitstream to) and in «Всегда декодировать». Skipped in a build
 * without the extension.
 */
@RunWith(Parameterized::class)
class FfmpegAudioTest(private val file: String, private val codec: String, private val mode: AudioOutputMode) {
    @Test
    fun decodesThroughTheFfmpegExtension() {
        assumeTrue("the test APK has no FFmpeg extension (-PpaFfmpegExtDir)", ffmpegExtensionAvailable())
        EngineUnderTest().use { under ->
            val engine = under.engine
            engine.setAudioOutputMode(mode)
            val decoders = Collections.synchronizedList(mutableListOf<String>())
            onMain {
                engine.exoPlayer.addAnalyticsListener(object : AnalyticsListener {
                    override fun onAudioDecoderInitialized(
                        eventTime: AnalyticsListener.EventTime,
                        decoderName: String,
                        initializedTimestampMs: Long,
                        initializationDurationMs: Long,
                    ) {
                        decoders += decoderName
                    }
                })
            }
            engine.openMedia(OpenRequest(listOf(MediaSource(Fixtures.uri(file), null)), 0u, 0uL, true))
            under.advance(0)
            var s = engine.state()
            assertTrue("loaded: $s", s.loaded && s.playing && s.error == null)
            assertEquals(1, s.audioTracks.size)

            // The audio renderer holds the clock: the position only moves while the decoded PCM is played.
            under.advance(2_000)
            s = engine.state()
            assertTrue("position after 2 s: ${s.positionMs} ($s)", s.positionMs >= 1_200uL && s.error == null)
            val stats = engine.stats()
            assertEquals(codec, stats.audioCodec)
            assertEquals("decoded to PCM, not passed through", false, stats.audioPassthrough)
            assertTrue("audio decoders: $decoders", decoders.any { it.startsWith("ffmpeg") })
        }
    }

    companion object {
        @JvmStatic
        @Parameterized.Parameters(name = "{0} {2}")
        fun data(): List<Array<Any>> = listOf(
            arrayOf("truehd.mkv", "truehd", AudioOutputMode.AUTO),
            arrayOf("truehd.mkv", "truehd", AudioOutputMode.DECODE),
            arrayOf("dts.mkv", "dts", AudioOutputMode.AUTO),
            arrayOf("dts.mkv", "dts", AudioOutputMode.DECODE),
        )

        /** `FfmpegLibrary.isAvailable()`, by reflection: the extension's classes are only in builds that have it. */
        fun ffmpegExtensionAvailable(): Boolean = runCatching {
            Class.forName("androidx.media3.decoder.ffmpeg.FfmpegLibrary").getMethod("isAvailable").invoke(null) as Boolean
        }.getOrDefault(false)
    }
}
