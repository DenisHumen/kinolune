// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.Choreographer
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.video.VideoFrameMetadataListener
import androidx.test.platform.app.InstrumentationRegistry
import dev.projectalpha.core.MediaSource
import dev.projectalpha.core.OpenRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import kotlin.math.abs

/**
 * PLAY-AND-006 "done when": ASS karaoke is in sync with the video within ±1 frame.
 *
 * karaoke.mkv (tools/make-fixtures.sh) shows its frame number in binary at the top, and its ASS track sings one 12 px
 * square per frame (`\k4` at 25 fps). Screenshots of the display (SurfaceFlinger: the video layer and the overlay as
 * the viewer sees them) give, for the same instant, the video frame N and the karaoke position K; K − N must stay
 * within one frame of its value on still frames (paused after a seek), which is the libass timing itself.
 *
 * An emulator without a GPU (`softwareGpu=1`, CI) shows every picture of the app's window some frames after the
 * video, which has a layer of its own: 2 to 9 frames, as its host has time (BUG-359). That delay is not the
 * player's, so there [WindowClock], drawn in the same window without libass, says which frame the window was meant
 * for, and the karaoke must be within one frame of it. The still frames are as strict as on a device.
 */
@OptIn(UnstableApi::class)
class SubtitleSyncTest {
    private val softwareGpu = InstrumentationRegistry.getArguments().getString("softwareGpu") == "1"

    /** On one screenshot: the video [frame], the [karaoke] position and the frame the [window] was drawn for. */
    private class Sample(val frame: Int, val karaoke: Int, val window: Int) {
        val diff get() = karaoke - frame
    }

    /**
     * The number of the video frame that is on screen when the window drawn now is presented, in 8 bits like the
     * video's own, from the release times Media3 reports. The plainest view there is: what the emulator adds to it,
     * it adds to the subtitles too.
     */
    private class WindowClock(context: Context) : View(context), Choreographer.FrameCallback {
        private val released = ArrayDeque<Pair<Int, Long>>()
        private var shown = 0
        private val paint = Paint()

        /** Playback thread. */
        fun release(frame: Int, releaseNs: Long) = synchronized(released) {
            released.addLast(frame to releaseNs)
            while (released.size > 64) released.removeFirst()
        }

        override fun onAttachedToWindow() {
            super.onAttachedToWindow()
            next()
        }

        private fun next() {
            if (!isAttachedToWindow) return
            if (Build.VERSION.SDK_INT >= 33) {
                Choreographer.getInstance().postVsyncCallback {
                    onVsync(it.preferredFrameTimeline.expectedPresentationTimeNanos)
                }
            } else {
                Choreographer.getInstance().postFrameCallback(this)
            }
        }

        override fun doFrame(frameTimeNanos: Long) =
            onVsync(frameTimeNanos + 2 * (1_000_000_000.0 / (display?.refreshRate ?: 60f)).toLong())

        private fun onVsync(presentNs: Long) {
            val frame = synchronized(released) { released.lastOrNull { it.second <= presentNs }?.first }
            if (frame != null && frame != shown) {
                shown = frame
                invalidate()
            }
            next()
        }

        override fun onDraw(canvas: Canvas) {
            val sx = width / 320f
            val sy = height / 240f
            for (bit in 0 until 8) {
                paint.color = if (shown shr bit and 1 == 1) Color.WHITE else Color.BLACK
                canvas.drawRect(40 * bit * sx, TOP * sy, 40 * (bit + 1) * sx, (TOP + 40) * sy, paint)
            }
        }

        companion object {
            const val TOP = 195
        }
    }

    private fun addWindowClock(under: EngineUnderTest) = onMain {
        val overlay = under.activity.video.subtitles
        val clock = WindowClock(overlay.context)
        val match = FrameLayout.LayoutParams.MATCH_PARENT
        overlay.addView(clock, FrameLayout.LayoutParams(match, match))
        under.engine.exoPlayer.setVideoFrameMetadataListener(
            VideoFrameMetadataListener { ptsUs, releaseNs, format, mediaFormat ->
                clock.release(Math.round(ptsUs / 40_000.0).toInt(), releaseNs)
                overlay.ass.frameListener.onVideoFrameAboutToBeRendered(ptsUs, releaseNs, format, mediaFormat)
            },
        )
    }

    @Test
    fun karaokeFollowsTheVideoFrames() {
        assumeTrue("libass (libmpv.so) must be in the test APK", LibAss.available)
        EngineUnderTest().use { under ->
            val engine = under.engine
            engine.openMedia(OpenRequest(listOf(MediaSource(Fixtures.uri("karaoke.mkv"), null)), 0u, 0uL, false))
            under.advance(0)
            addWindowClock(under)
            val ass = engine.state().subtitleTracks.single { it.codec == "ass" }
            assertEquals("ru", ass.language)
            engine.setSubtitleTrack(ass.id)
            under.advance(300)
            assertEquals(ass.id, engine.state().subtitleTrack)

            // Still frames: the offset of the libass timing on this sample.
            val still = listOf(1_120L, 2_440L, 4_800L, 6_960L, 8_000L).map { position ->
                engine.seek(position.toULong())
                under.advance(600)
                val s = capture(under)
                assertNotNull("paused at $position ms: no frame number or karaoke bar on screen", s)
                Log.i(TAG, "paused at $position ms: frame ${s!!.frame}, karaoke ${s.karaoke}, window ${s.window}")
                assertEquals("paused at $position ms", position / 40, s.frame.toLong())
                assertEquals("window clock paused at $position ms", s.frame, s.window)
                s
            }
            val offset = still.first().diff
            assertTrue("still frames: ${still.map { it.diff }}", still.all { it.diff == offset } && abs(offset) <= 1)

            // Playing: every screenshot within one frame of that offset.
            engine.seek(0uL)
            under.advance(300)
            engine.play()
            val playing = ArrayList<Sample>()
            val deadline = SystemClock.elapsedRealtime() + 20_000
            while (SystemClock.elapsedRealtime() < deadline && engine.state().positionMs < 9_400uL && !engine.state().completed) {
                capture(under)?.let { playing.add(it) }
                Thread.sleep(37)
            }
            val diffs = playing.map { it.diff - offset }
            Log.i(TAG, "playing: ${playing.size} screenshots, frames ${playing.firstOrNull()?.frame}..${playing.lastOrNull()?.frame}, K-N-offset histogram ${diffs.groupingBy { it }.eachCount().toSortedMap()}")
            assertTrue("too few screenshots while playing: ${playing.size}", playing.size >= 15)
            assertTrue("video did not advance: ${playing.map { it.frame }}", playing.last().frame - playing.first().frame >= 100)
            val behindWindow = playing.map { it.karaoke - it.window - offset }
            val windowDelay = playing.map { it.window - it.frame }
            Log.i(TAG, "playing: karaoke - window $behindWindow, window - video $windowDelay")
            if (softwareGpu) {
                val (early, late) = behindWindow.chunked((behindWindow.size + 1) / 2).map { median(it) }
                val what = "the bar is $early, then $late frames off its window: $behindWindow " +
                    "(the window off the video, the emulator's part: $windowDelay)"
                assertTrue(what, abs(early) <= 1 && abs(late) <= 1)
                return
            }
            val off = playing.filter { abs(it.diff - offset) > 1 }
            assertTrue("out of ±1 frame: ${off.map { "N=${it.frame} K=${it.karaoke}" }}", off.isEmpty())
        }
    }

    private fun median(values: List<Int>) = values.sorted()[values.size / 2]

    /** Frame number and karaoke position on screen now, or null when either cannot be read. */
    private fun capture(under: EngineUnderTest): Sample? {
        val (left, top, w, h) = onMain {
            val loc = IntArray(2)
            under.activity.video.surface.getLocationOnScreen(loc)
            listOf(loc[0], loc[1], under.activity.video.surface.width, under.activity.video.surface.height)
        }
        val shot = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return null
        try {
            val sx = w / 320.0
            val sy = h / 240.0
            fun pixel(x: Double, y: Double): Int = shot.getPixel((left + x * sx).toInt(), (top + y * sy).toInt())
            fun number(y: Double): Int {
                var number = 0
                for (bit in 0 until 8) {
                    val p = pixel(40.0 * bit + 20, y)
                    val luma = ((p shr 16 and 0xFF) + (p shr 8 and 0xFF) + (p and 0xFF)) / 3
                    if (luma > 128) number = number or (1 shl bit)
                }
                return number
            }
            val frame = number(20.0)
            val window = number(WindowClock.TOP + 20.0)
            val sung = sung(shot, left, top, sx, sy) ?: return null
            // The bar restarts every second (25 frames): take the second closest to the frame its window is for. Closest
            // to the video frame a delay of half a second and more would read as being early.
            val index = sung - 1
            val second = Math.round((window - index) / 25.0).toInt()
            return Sample(frame, second * 25 + index, window)
        } finally {
            shot.recycle()
        }
    }

    private fun sung(shot: Bitmap, left: Int, top: Int, sx: Double, sy: Double): Int? {
        val y = (top + (Bar.Y + 0.5) * sy).toInt()
        val x0 = (left + 4 * sx).toInt()
        val x1 = (left + 316 * sx).toInt()
        val row = IntArray(x1 - x0)
        shot.getPixels(row, 0, row.size, x0, y, row.size, 1)
        var green = 0
        var magenta = 0
        for (p in row) {
            val r = p shr 16 and 0xFF
            val g = p shr 8 and 0xFF
            val b = p and 0xFF
            if (Bar.isGreen(r, g, b)) green++ else if (Bar.isMagenta(r, g, b)) magenta++
        }
        val square = Bar.SQUARE * sx
        if (green + magenta < Bar.SQUARES * square * 0.9) return null
        return Math.round(green / square).toInt()
    }

    /** Diagnosis of BUG-359, not for the final version: where the time of a picture goes, by thread priority. */
    @Test
    fun whereTheTimeOfAPictureGoes() {
        assumeTrue("libass (libmpv.so) must be in the test APK", LibAss.available)
        for (priority in listOf(0, -4, -10)) EngineUnderTest().use { under ->
            val engine = under.engine
            engine.openMedia(OpenRequest(listOf(MediaSource(Fixtures.uri("karaoke.mkv"), null)), 0u, 0uL, false))
            under.advance(0)
            val overlay = under.activity.video.subtitles
            val lead = java.util.Collections.synchronizedList(ArrayList<Long>())
            val arrived = java.util.concurrent.ConcurrentHashMap<Long, Long>()
            onMain {
                engine.exoPlayer.setVideoFrameMetadataListener { ptsUs, releaseNs, format, mediaFormat ->
                    val now = System.nanoTime()
                    arrived[ptsUs / 1000] = now
                    lead.add((releaseNs - now) / 1_000_000)
                    overlay.ass.frameListener.onVideoFrameAboutToBeRendered(ptsUs, releaseNs, format, mediaFormat)
                }
            }
            engine.setSubtitleTrack(engine.state().subtitleTracks.single { it.codec == "ass" }.id)
            under.advance(300)
            val starts = java.util.Collections.synchronizedList(ArrayList<Long>())
            val cpu = java.util.Collections.synchronizedList(ArrayList<Long>())
            overlay.ass.beforeRender = {
                if (starts.isEmpty()) android.os.Process.setThreadPriority(priority)
                starts.add(System.nanoTime())
                cpu.add(android.os.Debug.threadCpuTimeNanos())
            }
            // When each picture's time is first seen on the main thread, against its frame's arrival.
            val shownAfter = java.util.Collections.synchronizedList(ArrayList<Long>())
            val vsyncs = java.util.Collections.synchronizedList(ArrayList<Long>())
            val running = java.util.concurrent.atomic.AtomicBoolean(true)
            var last = Long.MIN_VALUE
            val tick = object : Choreographer.FrameCallback {
                override fun doFrame(t: Long) {
                    vsyncs.add(System.nanoTime())
                    val shown = overlay.ass.shownMediaTimeMs
                    if (shown != last) {
                        last = shown
                        arrived[shown]?.let { shownAfter.add((System.nanoTime() - it) / 1_000_000) }
                    }
                    if (running.get()) Choreographer.getInstance().postFrameCallback(this)
                }
            }
            onMain { Choreographer.getInstance().postFrameCallback(tick) }
            engine.play()
            Thread.sleep(8_000)
            running.set(false)
            fun stats(v: List<Long>): String {
                val o = ArrayList(v).sorted()
                return if (o.isEmpty()) "none" else "n=${o.size} p10=${o[o.size / 10]} p50=${o[o.size / 2]} p90=${o[o.size * 9 / 10]}"
            }
            fun steps(v: List<Long>) = ArrayList(v).zipWithNext { a, b -> (b - a) / 1_000_000 }
            Log.i(
                TAG,
                "priority $priority, ms: lead ${stats(lead)}; between pictures ${stats(steps(starts))}; " +
                    "CPU per picture ${stats(steps(cpu))}; arrival to shown ${stats(shownAfter)}; vsync ${stats(steps(vsyncs))}",
            )
        }
    }

    /** BUG-255: when a picture takes longer than a frame, frames are skipped and the lag does not grow. */
    @Test
    fun aSlowDeviceSkipsPicturesInsteadOfFallingBehind() {
        assumeTrue("libass (libmpv.so) must be in the test APK", LibAss.available)
        EngineUnderTest().use { under ->
            val engine = under.engine
            engine.openMedia(OpenRequest(listOf(MediaSource(Fixtures.uri("karaoke.mkv"), null)), 0u, 0uL, false))
            under.advance(0)
            engine.setSubtitleTrack(engine.state().subtitleTracks.single { it.codec == "ass" }.id)
            under.advance(300)
            // 25 fps is a picture every 40 ms.
            val overlay = under.activity.video.subtitles.ass
            overlay.beforeRender = { Thread.sleep(100) }
            engine.play()
            val lags = ArrayList<Long>()
            val deadline = SystemClock.elapsedRealtime() + 20_000
            while (SystemClock.elapsedRealtime() < deadline && engine.state().positionMs < 8_000uL) {
                Thread.sleep(500)
                lags.add(engine.state().positionMs.toLong() - onMain { overlay.shownMediaTimeMs })
            }
            Log.i(TAG, "slow pictures: behind the video by $lags ms")
            assertTrue("too few samples: $lags", lags.size >= 8)
            assertTrue("the subtitles fall behind the video, ms: $lags", lags.takeLast(4).all { it < 1_000 })
        }
    }

    private companion object {
        const val TAG = "PLAYAND006"
    }
}
