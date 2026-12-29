// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FilmHapticsWaveTest {
    private val start = 1000.0

    private fun p(ms: Int, intensity: Double, sharpness: Double = 0.2) =
        FilmHapticsPoint(start + ms / 1000.0, intensity, sharpness)

    /** The amplitude [ms] after the beginning of the effect; 0 after its end. */
    private fun Waveform.at(ms: Int): Int {
        var end = 0L
        for ((i, t) in timings.withIndex()) {
            end += t
            if (ms < end) return amplitudes[i]
        }
        return 0
    }

    @Test
    fun theCurveIsFollowedAndEndsInSilence() {
        val wave = FilmHapticsWave()
        wave.add(listOf(p(0, 1.0), p(100, 0.0)), emptyList(), ends = true)
        val w = wave.next(start)!!
        assertEquals(100L, w.length)
        assertTrue("falls: ${w.amplitudes.toList()}", w.amplitudes.toList().zipWithNext().all { (a, b) -> b < a })
        // Full strength leaves room for a blow.
        assertEquals(0.95 * 0.7 * 255, w.at(0).toDouble(), 1.0)
        assertNull("nothing more to play", wave.next(start + 0.2))
    }

    @Test
    fun aBlowStandsOutAtItsMoment() {
        val wave = FilmHapticsWave()
        wave.add(listOf(p(0, 0.5), p(100, 0.5)), listOf(p(40, 1.0, 1.0)), ends = true)
        val w = wave.next(start)!!
        assertEquals(255, w.at(45))
        assertEquals((0.35 * 255).toInt(), w.at(35))
        assertTrue("a sharp blow is short", w.at(65) < 100)
        // A dull one is longer.
        assertTrue(FilmHapticsWave.length(p(0, 1.0, 0.0)) > FilmHapticsWave.length(p(0, 1.0, 1.0)))
    }

    @Test
    fun aRunningEffectIsNotStartedAgainWithoutNeed() {
        val wave = FilmHapticsWave()
        var effects = 0
        var last: FilmHapticsPoint? = null
        // A second of a steady rumble in batches of 30 ms, 100 ms ahead, as Dart sends them.
        for (ms in 0 until 1000 step 30) {
            val points = listOfNotNull(last) + listOf(p(ms + 85, 0.6), p(ms + 100, 0.6))
            wave.add(points, emptyList(), ends = false)
            last = points.last()
            val w = wave.next(start + ms / 1000.0) ?: continue
            effects++
            assertTrue("no gap before the next one", w.length >= 100)
        }
        assertTrue("$effects effects a second", effects in 10..20)
    }

    @Test
    fun aBlowIsNotLostBehindARunningEffect() {
        val wave = FilmHapticsWave()
        wave.add(listOf(p(0, 0.5), p(100, 0.5)), emptyList(), ends = false)
        assertNotNull(wave.next(start))
        assertNull(wave.next(start + 0.010))
        wave.add(emptyList(), listOf(p(105, 0.9)), ends = false)
        val w = wave.next(start + 0.010)!!
        assertEquals(230, w.at(100)) // 0.9 of 255
        // The curve goes on under it.
        assertEquals((0.35 * 255).toInt(), w.at(20))
    }

    @Test
    fun silenceFromDartEndsTheVibration() {
        val wave = FilmHapticsWave()
        wave.add(listOf(p(0, 0.8), p(100, 0.8)), emptyList(), ends = false)
        val w = wave.next(start)!!
        assertEquals("the curve and a little patience", 180L, w.length)
        assertNull(wave.next(start + 0.5))
        // The next scene is not joined to the old one.
        wave.add(listOf(p(700, 0.5), p(750, 0.5)), emptyList(), ends = false)
        val next = wave.next(start + 0.6)!!
        assertEquals(0, next.at(50))
        assertTrue(next.at(110) > 0)
    }

    @Test
    fun nothingIsLeftAfterClear() {
        val wave = FilmHapticsWave()
        wave.add(listOf(p(0, 1.0), p(100, 1.0)), listOf(p(50, 1.0)), ends = false)
        wave.clear()
        assertNull(wave.next(start))
    }

    @Test
    fun aLateBatchStartsInTheMiddle() {
        val wave = FilmHapticsWave()
        wave.add(listOf(p(0, 0.0), p(100, 1.0)), emptyList(), ends = true)
        val w = wave.next(start + 0.05)!!
        assertEquals(50L, w.length)
        assertTrue("begins at half the way up", abs(w.at(0) - 0.55 * 0.7 * 255) < 2)
    }

    @Test
    fun unpacksWhatDartSends() {
        val points = FilmHapticsWave.unpack(doubleArrayOf(1.0, 0.5, 0.25, 2.0, 7.0, -1.0))
        assertEquals(listOf(FilmHapticsPoint(1.0, 0.5, 0.25), FilmHapticsPoint(2.0, 1.0, 0.0)), points)
        assertEquals(emptyList<FilmHapticsPoint>(), FilmHapticsWave.unpack(null))
    }
}
