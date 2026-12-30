// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import android.media.AudioDeviceInfo
import kotlin.math.atan2
import kotlin.math.max
import kotlin.math.sqrt

/** PLAY-023: what the sensors and the audio system say, in the words of Dart's `FilmHapticsGate`. Pure code. */
internal object FilmHapticsAround {
    /**
     * Names of Dart's `SoundRoute` for `AudioDeviceInfo` types. [exact]: these are the devices that play the film;
     * otherwise all that are connected (Android 12 and older), and the phone's own speaker is always among them.
     */
    fun routes(types: Collection<Int>, exact: Boolean): List<String> {
        val names = types.filter { exact || it != AudioDeviceInfo.TYPE_TELEPHONY }.map(::route).distinct()
        return if (exact || names.size < 2) names else names - "speaker"
    }

    private fun route(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE,
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE,
        -> "speaker"
        // Bluetooth speakers and hearing aids too: the sound is not in the phone.
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_BLE_SPEAKER,
        AudioDeviceInfo.TYPE_BLE_BROADCAST,
        AudioDeviceInfo.TYPE_HEARING_AID,
        -> "headphones"
        AudioDeviceInfo.TYPE_HDMI,
        AudioDeviceInfo.TYPE_HDMI_ARC,
        AudioDeviceInfo.TYPE_HDMI_EARC,
        -> "display"
        // The screen and the sound go to another device.
        AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "cast"
        else -> "other"
    }
}

/**
 * How the phone was held during a second, from samples of the gravity sensor: x, y, z. The sensor is fused, so shaking
 * (our own vibration too) does not move it, but the smallest turn of a hand does.
 */
internal class HoldMeter {
    private val samples = ArrayList<DoubleArray>()
    private var since = 0L

    /** [at] in nanoseconds. The map for Dart's `HoldSample` once a second, else null. */
    fun add(x: Double, y: Double, z: Double, at: Long): Map<String, Any>? {
        if (samples.isEmpty()) since = at
        samples += doubleArrayOf(x, y, z)
        val seconds = (at - since) / 1e9
        if (seconds < 1) return null
        val held = hold(seconds)
        samples.clear()
        return held
    }

    private fun hold(seconds: Double): Map<String, Any> {
        val mean = DoubleArray(3) { axis -> samples.sumOf { it[axis] } / samples.size }
        val length = sqrt(mean.sumOf { it * it })
        var tilt = 0.0
        for (s in samples) {
            // The cross product keeps small angles exact, acos does not.
            val cx = s[1] * mean[2] - s[2] * mean[1]
            val cy = s[2] * mean[0] - s[0] * mean[2]
            val cz = s[0] * mean[1] - s[1] * mean[0]
            val dot = s[0] * mean[0] + s[1] * mean[1] + s[2] * mean[2]
            tilt = max(tilt, Math.toDegrees(atan2(sqrt(cx * cx + cy * cy + cz * cz), dot)))
        }
        return mapOf(
            "seconds" to seconds,
            "tilt" to tilt,
            // Android measures the push of the table: +z with the screen up.
            "faceDown" to (length > 0 && mean[2] / length < -0.85),
        )
    }
}
