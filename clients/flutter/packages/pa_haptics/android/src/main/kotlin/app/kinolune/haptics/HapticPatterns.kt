// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import android.os.VibrationEffect
import android.view.HapticFeedbackConstants

/** One primitive of a composition: [id] is `VibrationEffect.Composition.PRIMITIVE_*`. */
internal data class Prim(val id: Int, val scale: Float, val delayMs: Int = 0)

/** One pulse of the waveform fallback: silence, then [onMs] at [amplitude] (1..255). */
internal data class Pulse(val offMs: Long, val onMs: Long, val amplitude: Int)

/**
 * The pattern of one event (UI-062), best first:
 * 1. [primitives] — a composition (API 30+, when the device has all of them);
 * 2. [altPrimitives] — the same idea with the basic primitives (CLICK, TICK,
 *    QUICK_RISE/FALL) for devices without LOW_TICK or THUD;
 * 3. [predefined] — `VibrationEffect.EFFECT_*` (API 29+);
 * 4. [pulses] — a waveform with amplitudes (API 26+, amplitude control);
 * 5. [constant] — `HapticFeedbackConstants` on the window (any API, honours
 *    the system touch feedback switch by itself).
 * Scales and amplitudes are for the medium intensity.
 */
internal data class HapticPattern(
    val primitives: List<Prim>,
    val altPrimitives: List<Prim>?,
    val predefined: Int,
    val pulses: List<Pulse>,
    val constant: Int,
)

internal enum class Intensity(val factor: Float) {
    LIGHT(0.6f),
    MEDIUM(1.0f),
    STRONG(1.4f);

    companion object {
        fun of(name: String?): Intensity = when (name) {
            "light" -> LIGHT
            "strong" -> STRONG
            else -> MEDIUM
        }
    }
}

internal object HapticPatterns {
    // VibrationEffect.Composition.PRIMITIVE_*: CLICK, QUICK_RISE, SLOW_RISE,
    // QUICK_FALL and TICK are API 30, THUD and LOW_TICK API 31.
    private const val CLICK = VibrationEffect.Composition.PRIMITIVE_CLICK
    private const val THUD = VibrationEffect.Composition.PRIMITIVE_THUD
    private const val QUICK_RISE = VibrationEffect.Composition.PRIMITIVE_QUICK_RISE
    private const val QUICK_FALL = VibrationEffect.Composition.PRIMITIVE_QUICK_FALL
    private const val TICK = VibrationEffect.Composition.PRIMITIVE_TICK
    private const val LOW_TICK = VibrationEffect.Composition.PRIMITIVE_LOW_TICK

    private const val E_CLICK = VibrationEffect.EFFECT_CLICK
    private const val E_DOUBLE = VibrationEffect.EFFECT_DOUBLE_CLICK
    private const val E_TICK = VibrationEffect.EFFECT_TICK
    private const val E_HEAVY = VibrationEffect.EFFECT_HEAVY_CLICK

    private const val K_TAP = HapticFeedbackConstants.VIRTUAL_KEY
    private const val K_KEY = HapticFeedbackConstants.KEYBOARD_TAP
    private const val K_TICK = HapticFeedbackConstants.CLOCK_TICK
    private const val K_CONTEXT = HapticFeedbackConstants.CONTEXT_CLICK
    private const val K_LONG = HapticFeedbackConstants.LONG_PRESS

    private fun p(vararg prims: Prim) = prims.toList()

    /** Event name (Dart `HapticEvent.name`) → pattern. */
    val table: Map<String, HapticPattern> = mapOf(
        // A crisp, short click.
        "tap" to HapticPattern(p(Prim(CLICK, 0.5f)), null, E_CLICK, listOf(Pulse(0, 12, 140)), K_TAP),
        // Softer than a button: a tick.
        "cardTap" to HapticPattern(p(Prim(TICK, 0.6f)), null, E_TICK, listOf(Pulse(0, 8, 100)), K_KEY),
        // On: firm click; off: lighter tick — the two feel different.
        "toggleOn" to HapticPattern(p(Prim(CLICK, 0.8f)), null, E_CLICK, listOf(Pulse(0, 14, 190)), K_CONTEXT),
        "toggleOff" to HapticPattern(p(Prim(TICK, 0.7f)), null, E_TICK, listOf(Pulse(0, 10, 120)), K_TICK),
        "selection" to HapticPattern(p(Prim(TICK, 0.45f)), null, E_TICK, listOf(Pulse(0, 8, 90)), K_TICK),
        // A detent of a wheel: the low tick, very short.
        "pickerTick" to HapticPattern(
            p(Prim(LOW_TICK, 0.8f)), p(Prim(TICK, 0.35f)), E_TICK, listOf(Pulse(0, 6, 70)), K_TICK,
        ),
        // A soft fall-off, like a page settling.
        "pageChange" to HapticPattern(
            p(Prim(QUICK_FALL, 0.35f)), null, E_TICK, listOf(Pulse(0, 10, 80)), K_TICK,
        ),
        // A swoosh that ends with a tick when the item leaves.
        "swipe" to HapticPattern(
            p(Prim(QUICK_FALL, 0.5f), Prim(TICK, 0.5f, 20)), null, E_TICK,
            listOf(Pulse(0, 16, 110)), K_KEY,
        ),
        // A deep thud.
        "longPress" to HapticPattern(
            p(Prim(THUD, 0.7f)), p(Prim(CLICK, 1.0f)), E_HEAVY, listOf(Pulse(0, 25, 220)), K_LONG,
        ),
        // Tension, then the release.
        "refresh" to HapticPattern(
            p(Prim(QUICK_RISE, 0.4f), Prim(CLICK, 0.8f)), null, E_CLICK,
            listOf(Pulse(0, 15, 180)), K_CONTEXT,
        ),
        // Two rising clicks.
        "success" to HapticPattern(
            p(Prim(CLICK, 0.5f), Prim(CLICK, 0.9f, 90)), null, E_DOUBLE,
            listOf(Pulse(0, 12, 140), Pulse(90, 14, 220)), K_CONTEXT,
        ),
        // Strong, then weak.
        "warning" to HapticPattern(
            p(Prim(CLICK, 0.9f), Prim(TICK, 0.6f, 140)), null, E_DOUBLE,
            listOf(Pulse(0, 18, 220), Pulse(140, 10, 120)), K_LONG,
        ),
        // Three falling knocks.
        "error" to HapticPattern(
            p(Prim(THUD, 0.9f), Prim(CLICK, 0.7f, 80), Prim(CLICK, 0.5f, 80)),
            p(Prim(CLICK, 1.0f), Prim(CLICK, 0.8f, 70), Prim(CLICK, 0.6f, 70)),
            E_HEAVY, listOf(Pulse(0, 20, 255), Pulse(70, 15, 200), Pulse(70, 12, 150)), K_LONG,
        ),
        "scrubTick" to HapticPattern(
            p(Prim(LOW_TICK, 0.6f)), p(Prim(TICK, 0.3f)), E_TICK, listOf(Pulse(0, 5, 60)), K_TICK,
        ),
        "scrubChapter" to HapticPattern(
            p(Prim(CLICK, 0.65f)), null, E_CLICK, listOf(Pulse(0, 12, 170)), K_CONTEXT,
        ),
        // Play rises into a click, pause clicks and falls away.
        "play" to HapticPattern(
            p(Prim(QUICK_RISE, 0.45f), Prim(CLICK, 0.7f)), null, E_CLICK,
            listOf(Pulse(0, 14, 180)), K_TAP,
        ),
        "pause" to HapticPattern(
            p(Prim(CLICK, 0.7f), Prim(QUICK_FALL, 0.35f)), null, E_CLICK,
            listOf(Pulse(0, 14, 160)), K_TAP,
        ),
    )

    fun scaled(prims: List<Prim>, intensity: Intensity) =
        prims.map { it.copy(scale = (it.scale * intensity.factor).coerceIn(0.05f, 1.0f)) }

    fun scaledPulses(pulses: List<Pulse>, intensity: Intensity) =
        pulses.map { it.copy(amplitude = (it.amplitude * intensity.factor).toInt().coerceIn(1, 255)) }

    /** The predefined effect, one step lighter or heavier by [intensity]. */
    fun predefined(effect: Int, intensity: Intensity): Int = when (intensity) {
        Intensity.LIGHT -> if (effect == E_CLICK || effect == E_HEAVY) E_TICK else effect
        Intensity.STRONG -> when (effect) {
            E_TICK -> E_CLICK
            E_CLICK -> E_HEAVY
            else -> effect
        }
        Intensity.MEDIUM -> effect
    }
}
