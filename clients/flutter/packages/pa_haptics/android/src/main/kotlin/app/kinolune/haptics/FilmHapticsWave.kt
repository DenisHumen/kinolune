// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import kotlin.math.max
import kotlin.math.roundToInt

/** The vibration at a moment; [time] in seconds of the caller's clock. */
internal data class FilmHapticsPoint(val time: Double, val intensity: Double, val sharpness: Double)

/** What `VibrationEffect.createWaveform` takes: milliseconds and 0..255. */
internal class Waveform(val timings: LongArray, val amplitudes: IntArray) {
    val length: Long get() = timings.sum()
    val silent: Boolean get() = amplitudes.all { it == 0 }
}

/**
 * PLAY-023: the curve and the blows of a film as waveforms for the vibrator. Pure code, no Android.
 *
 * Android has no curve that goes on while it plays (Core Haptics has): a new effect replaces the running one. So the
 * waveform is drawn anew from the present moment to the end of what is known, and only when the running one is about to
 * end or lacks something. Starting an effect too often would be felt as gaps.
 */
internal class FilmHapticsWave {
    private val curve = ArrayList<FilmHapticsPoint>()
    private val hits = ArrayList<FilmHapticsPoint>()
    private var ended = true

    /** Until when the effect given out last goes. */
    private var givenUntil = 0.0

    /** Adds a batch; the curve goes on from its first point. */
    fun add(points: List<FilmHapticsPoint>, blows: List<FilmHapticsPoint>, ends: Boolean) {
        points.firstOrNull()?.let { first -> curve.removeAll { it.time >= first.time } }
        curve += points
        hits += blows
        if (points.isNotEmpty() || ends) ended = ends
        if (blows.isNotEmpty() || ends) givenUntil = 0.0
    }

    /** The effect to start at [now], or null while the running one will do. */
    fun next(now: Double): Waveform? {
        forget(now)
        val last = curve.lastOrNull()
        // Without news from Dart the vibration fades by itself soon after its curve: nothing hums on.
        val curveEnds = if (last == null) now else if (ended) last.time else last.time + PATIENCE
        val end = max(curveEnds, hits.maxOfOrNull { it.time + length(it) } ?: now)
        if (end <= now || givenUntil - now >= RENEW) return null
        val wave = draw(now, end)
        givenUntil = end
        return if (wave.silent) null else wave
    }

    fun clear() {
        curve.clear()
        hits.clear()
        ended = true
        givenUntil = 0.0
    }

    private fun forget(now: Double) {
        hits.removeAll { it.time + length(it) <= now }
        // The last point before now stays: the line starts there.
        val next = curve.indexOfFirst { it.time > now }
        val old = if (next < 0) curve.size - 1 else next - 1
        if (old > 0) curve.subList(0, old).clear()
        if (next < 0 && (ended || curve.lastOrNull()?.let { it.time + PATIENCE <= now } == true)) curve.clear()
    }

    private fun draw(now: Double, end: Double): Waveform {
        val timings = ArrayList<Long>()
        val amplitudes = ArrayList<Int>()
        val steps = ((end - now) / STEP + 0.999).toInt()
        for (i in 0 until steps) {
            val amplitude = (at(now + (i + 0.5) * STEP).coerceIn(0.0, 1.0) * 255).roundToInt()
            if (amplitudes.lastOrNull() == amplitude) {
                timings[timings.size - 1] += STEP_MS
            } else {
                timings += STEP_MS
                amplitudes += amplitude
            }
        }
        return Waveform(timings.toLongArray(), amplitudes.toIntArray())
    }

    /** One motor plays both, so the curve leaves room for a blow to stand out. */
    private fun at(time: Double): Double {
        val blow = hits.filter { time >= it.time && time < it.time + length(it) }.maxOfOrNull { it.intensity } ?: 0.0
        return max(blow, curveAt(time) * CURVE)
    }

    private fun curveAt(time: Double): Double {
        val next = curve.indexOfFirst { it.time >= time }
        if (next < 0) return if (ended) 0.0 else curve.lastOrNull()?.intensity ?: 0.0
        if (next == 0) return if (curve[0].time - time < STEP) curve[0].intensity else 0.0
        val a = curve[next - 1]
        val b = curve[next]
        return a.intensity + (b.intensity - a.intensity) * (time - a.time) / (b.time - a.time)
    }

    companion object {
        const val STEP_MS = 10L
        private const val STEP = STEP_MS / 1000.0

        /** The curve goes on this long after its last point while more is expected. */
        private const val PATIENCE = 0.080

        /** A new effect starts when the running one has less than this left. Batches come every 30 ms. */
        private const val RENEW = 0.125
        private const val CURVE = 0.7

        /** A sharp blow is short, a dull one longer: a motor has no other sharpness. */
        fun length(hit: FilmHapticsPoint): Double = 0.030 - 0.015 * hit.sharpness.coerceIn(0.0, 1.0)

        /** Triples of time, intensity and sharpness, as Dart packs them. */
        fun unpack(values: DoubleArray?): List<FilmHapticsPoint> =
            (0 until (values?.size ?: 0) / 3).map {
                FilmHapticsPoint(
                    values!![it * 3],
                    values[it * 3 + 1].coerceIn(0.0, 1.0),
                    values[it * 3 + 2].coerceIn(0.0, 1.0),
                )
            }
    }
}
