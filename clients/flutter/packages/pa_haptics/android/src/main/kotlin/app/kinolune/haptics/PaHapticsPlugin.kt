// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import android.app.Activity
import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * UI-062: plays the pattern of a Dart `HapticEvent` (see [HapticPatterns]).
 * Channel `app.kinolune/haptics`:
 * - `play {event, intensity}` → true when something was played;
 * - `capabilities` → `{vibrator, amplitude, primitives, systemOn, sdk}` for
 *   diagnostics and the emulator check.
 * The system «Touch feedback» switch is honoured: off → nothing plays.
 */
class PaHapticsPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private var channel: MethodChannel? = null
    private var context: Context? = null
    private var activity: Activity? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "app.kinolune/haptics").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "play" -> {
                val event = call.argument<String>("event")
                val intensity = Intensity.of(call.argument<String>("intensity"))
                result.success(event != null && play(event, intensity))
            }
            "capabilities" -> result.success(capabilities())
            else -> result.notImplemented()
        }
    }

    private fun vibrator(): Vibrator? {
        val ctx = context ?: return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ctx.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            ctx.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
    }

    /** Settings › Sound & vibration › «Touch feedback» (on when unknown). */
    private fun systemTouchFeedbackOn(): Boolean {
        val ctx = context ?: return false
        return try {
            Settings.System.getInt(ctx.contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1) != 0
        } catch (e: Exception) {
            true
        }
    }

    private fun play(event: String, intensity: Intensity): Boolean {
        val pattern = HapticPatterns.table[event] ?: return false
        if (!systemTouchFeedbackOn()) return false
        val vibrator = vibrator()
        if (vibrator == null || !vibrator.hasVibrator()) return viewFeedback(pattern)
        return try {
            val effect = effectFor(vibrator, pattern, intensity) ?: return viewFeedback(pattern)
            vibrate(vibrator, effect)
            true
        } catch (e: Exception) {
            Log.w(TAG, "haptics $event: ${e.message}")
            viewFeedback(pattern)
        }
    }

    private fun effectFor(vibrator: Vibrator, pattern: HapticPattern, intensity: Intensity): VibrationEffect? {
        val sdk = Build.VERSION.SDK_INT
        if (sdk >= Build.VERSION_CODES.R) {
            for (prims in listOfNotNull(pattern.primitives, pattern.altPrimitives)) {
                val ids = prims.map { it.id }.distinct().toIntArray()
                if (vibrator.areAllPrimitivesSupported(*ids)) {
                    val composition = VibrationEffect.startComposition()
                    for (p in HapticPatterns.scaled(prims, intensity)) {
                        composition.addPrimitive(p.id, p.scale, p.delayMs)
                    }
                    return composition.compose()
                }
            }
        }
        if (sdk >= Build.VERSION_CODES.Q) {
            return VibrationEffect.createPredefined(HapticPatterns.predefined(pattern.predefined, intensity))
        }
        if (sdk >= Build.VERSION_CODES.O && vibrator.hasAmplitudeControl()) {
            val pulses = HapticPatterns.scaledPulses(pattern.pulses, intensity)
            val timings = pulses.flatMap { listOf(it.offMs, it.onMs) }.toLongArray()
            val amplitudes = pulses.flatMap { listOf(0, it.amplitude) }.toIntArray()
            return VibrationEffect.createWaveform(timings, amplitudes, -1)
        }
        return null
    }

    private fun vibrate(vibrator: Vibrator, effect: VibrationEffect) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // USAGE_TOUCH: the system applies the «Touch feedback» switch and
            // its strength to it as to its own feedback.
            vibrator.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH))
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(
                effect,
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
        }
    }

    /** Old devices: the window's own haptic feedback. */
    private fun viewFeedback(pattern: HapticPattern): Boolean {
        val view = activity?.window?.decorView ?: return false
        return view.performHapticFeedback(pattern.constant)
    }

    private fun capabilities(): Map<String, Any> {
        val vibrator = vibrator()
        val sdk = Build.VERSION.SDK_INT
        val primitives = if (vibrator != null && sdk >= Build.VERSION_CODES.R) {
            val all = HapticPatterns.table.values.flatMap { it.primitives }.map { it.id }.distinct()
            all.filter { vibrator.areAllPrimitivesSupported(it) }.size
        } else {
            0
        }
        return mapOf(
            "vibrator" to (vibrator?.hasVibrator() == true),
            "amplitude" to (sdk >= Build.VERSION_CODES.O && vibrator?.hasAmplitudeControl() == true),
            "primitives" to primitives,
            "systemOn" to systemTouchFeedbackOn(),
            "sdk" to sdk,
        )
    }

    private companion object {
        const val TAG = "PaHaptics"
    }
}
