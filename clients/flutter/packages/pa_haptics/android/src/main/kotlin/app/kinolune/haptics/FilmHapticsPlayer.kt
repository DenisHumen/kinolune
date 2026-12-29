// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log

/** PLAY-023: plays the vibration with the film. Main thread only. */
internal class FilmHapticsPlayer(context: Context) {
    private val vibrator: Vibrator? = defaultVibrator(context)
    private val wave = FilmHapticsWave()
    private var sounding = false

    /** Without amplitude control only the blows are felt (Android 8 and newer). */
    val supported: Boolean
        get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && vibrator?.hasVibrator() == true

    fun play(points: List<FilmHapticsPoint>, hits: List<FilmHapticsPoint>, ends: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || !supported) return
        val motor = vibrator ?: return
        // A motor that is only on or off would buzz through the whole curve.
        wave.add(if (motor.hasAmplitudeControl()) points else emptyList(), hits, ends)
        val next = wave.next(now()) ?: return
        try {
            vibrate(motor, VibrationEffect.createWaveform(next.timings, next.amplitudes, -1))
            sounding = true
        } catch (e: RuntimeException) {
            Log.w("PaHaptics", "film: ${e.message}")
        }
    }

    /** Nothing more is felt, also of what is planned already. */
    fun flush() {
        wave.clear()
        // `cancel` would also end a tap of the interface: only ours is stopped.
        if (sounding) vibrator?.cancel()
        sounding = false
    }

    private fun vibrate(motor: Vibrator, effect: VibrationEffect) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // The system scales it by its own «Media vibration» setting.
            motor.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_MEDIA))
        } else {
            @Suppress("DEPRECATION")
            motor.vibrate(
                effect,
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build(),
            )
        }
    }

    companion object {
        /** The clock of the batches: seconds, the same for the whole device. */
        fun now(): Double = System.nanoTime() / 1e9

        fun defaultVibrator(context: Context): Vibrator? =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                context.getSystemService(VibratorManager::class.java)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
    }
}
