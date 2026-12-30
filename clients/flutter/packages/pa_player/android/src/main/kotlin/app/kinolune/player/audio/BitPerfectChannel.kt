// SPDX-License-Identifier: MPL-2.0
package app.kinolune.player.audio

import android.annotation.TargetApi
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioMixerAttributes
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Channel `app.kinolune/bit_perfect` (MUS-009): from Android 14 on, a USB DAC can take this app's music unchanged.
 * The system then neither mixes nor resamples, as long as the stream has exactly the format asked for here.
 *
 * - `available` → whether this Android can do it at all;
 * - `take {rate, bits}` → `s16`, `s24` or `s32`, the format to play in, or null: no USB DAC, or not this rate;
 * - `give` → the DAC is shared again;
 * - the call back `lost`: the DAC was unplugged.
 */
class BitPerfectChannel : MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var context: Context? = null
    private var taken: AudioDeviceInfo? = null

    private val unplugged = object : AudioDeviceCallback() {
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) {
            val id = taken?.id ?: return
            if (removed.none { it.id == id }) return
            give()
            channel?.invokeMethod("lost", null)
        }
    }

    fun attachToEngine(messenger: BinaryMessenger, context: Context) {
        this.context = context
        channel = MethodChannel(messenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    fun detachFromEngine() {
        give()
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "available" -> result.success(available())
            "take" -> {
                give()
                val rate = call.argument<Int>("rate") ?: 0
                val bits = call.argument<Int>("bits") ?: 0
                val format = if (available()) runCatching { take(rate, bits) }.onFailure(::log).getOrNull() else null
                result.success(format?.id)
            }
            "give" -> {
                give()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun available(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
        context?.packageManager?.hasSystemFeature(PackageManager.FEATURE_USB_HOST) == true

    @TargetApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun take(rate: Int, bits: Int): DacFormat? {
        val audio = audioManager() ?: return null
        val dac = audio.getAudioDevicesForAttributes(MUSIC).singleOrNull { it.type in USB } ?: return null
        val offered = audio.getSupportedMixerAttributes(dac)
        val modes = offered.map {
            DacMode(
                encoding = it.format.encoding,
                sampleRate = it.format.sampleRate,
                stereo = it.format.channelMask == AudioFormat.CHANNEL_OUT_STEREO,
                bitPerfect = it.mixerBehavior == AudioMixerAttributes.MIXER_BEHAVIOR_BIT_PERFECT,
            )
        }
        val (at, format) = BitPerfectChoice.pick(modes, rate, bits) ?: return null
        if (!audio.setPreferredMixerAttributes(MUSIC, dac, offered[at])) return null
        taken = dac
        audio.registerAudioDeviceCallback(unplugged, Handler(Looper.getMainLooper()))
        return format
    }

    private fun give() {
        val dac = taken ?: return
        taken = null
        val audio = audioManager() ?: return
        audio.unregisterAudioDeviceCallback(unplugged)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        // An unplugged DAC is not known any more.
        runCatching { audio.clearPreferredMixerAttributes(MUSIC, dac) }.onFailure(::log)
    }

    private fun audioManager() = context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    private fun log(e: Throwable) {
        Log.w("pa_player", "bit-perfect output: $e")
    }

    companion object {
        const val CHANNEL = "app.kinolune/bit_perfect"

        private val USB = setOf(
            AudioDeviceInfo.TYPE_USB_DEVICE,
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_USB_ACCESSORY,
        )

        /** Only the usage counts, the same as mpv's `aaudio` output gives its stream. */
        private val MUSIC: AudioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
    }
}
