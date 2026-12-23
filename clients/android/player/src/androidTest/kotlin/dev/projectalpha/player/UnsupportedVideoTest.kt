// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import androidx.media3.common.MimeTypes
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import dev.projectalpha.core.EngineEvent
import dev.projectalpha.core.EngineException
import dev.projectalpha.core.EngineListener
import dev.projectalpha.core.MediaSource
import dev.projectalpha.core.OpenRequest
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList

/**
 * BUG-209: a video the device has no decoder for is an error before `Loaded`, so the app opens the standard player.
 * Media3 itself plays the sound over a black picture.
 */
class UnsupportedVideoTest {
    @Test
    fun mpeg2() {
        assumeTrue(
            "this device decodes MPEG-2",
            MediaCodecUtil.getDecoderInfos(MimeTypes.VIDEO_MPEG2, false, false).isEmpty(),
        )
        refuses("mpeg2.ts")
    }

    @Test
    fun prores() = refuses("prores.mov")

    /** The next file of a playlist: the error, and the engine plays again after a new `open`. */
    @Test
    fun nextInPlaylist() = EngineUnderTest().use { under ->
        val engine = under.engine
        val good = MediaSource(Fixtures.uri("h264.mkv"), null)
        engine.openMedia(OpenRequest(listOf(good, MediaSource(Fixtures.uri("prores.mov"), null)), 0u, 0uL, true))
        under.advance(0)
        assertTrue("${engine.state()}", engine.state().loaded)
        engine.jump(1u)
        under.advance(500)
        assertTrue("${engine.state()}", engine.state().error is EngineException.Unsupported)

        engine.openMedia(OpenRequest(listOf(good), 0u, 0uL, true))
        under.advance(1_000)
        val s = engine.state()
        assertTrue("$s", s.loaded && s.playing && s.error == null && s.positionMs > 0uL)
    }

    private fun refuses(file: String) = EngineUnderTest().use { under ->
        val events = CopyOnWriteArrayList<EngineEvent>()
        under.engine.setListener(object : EngineListener {
            override fun onEvent(event: EngineEvent) {
                events += event
            }
        })
        under.engine.openMedia(OpenRequest(listOf(MediaSource(Fixtures.uri(file), null)), 0u, 0uL, true))
        under.advance(0)
        val s = under.engine.state()
        assertTrue("$s", s.error is EngineException.Unsupported)
        assertFalse("$events", events.any { it is EngineEvent.Loaded })
        // Not even the sound goes on.
        assertFalse("still playing", onMain { under.engine.exoPlayer.isPlaying })
    }
}
