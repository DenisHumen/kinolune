// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.display.DisplayManager
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager

/**
 * PLAY-023: where the sound goes, the battery, other screens and whether the phone is held. The rules themselves are in
 * Dart (`FilmHapticsGate`). Main thread only.
 */
internal class FilmHapticsSurroundings(
    private val context: Context,
    private val onChange: (Map<String, Any>) -> Unit,
    private val onHold: (Map<String, Any>) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private val displays = context.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
    private val power = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager

    private var watching = false
    private var battery = -1.0
    private var told: Map<String, Any>? = null
    private var meter = HoldMeter()

    private val outputs = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) = report()

        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) = report()
    }

    private val screens = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(id: Int) = report()

        override fun onDisplayRemoved(id: Int) = report()

        override fun onDisplayChanged(id: Int) {}
    }

    private val events = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_BATTERY_CHANGED) charge(intent)
            report()
        }
    }

    private val motion = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            val (x, y, z) = event.values
            meter.add(x.toDouble(), y.toDouble(), z.toDouble(), event.timestamp)?.let { if (watching) onHold(it) }
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    fun start() {
        told = null
        if (!watching) {
            watching = true
            audio?.registerAudioDeviceCallback(outputs, main)
            displays?.registerDisplayListener(screens, main)
            // Only the system sends these. The battery answers at once with its last state.
            val wanted = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
            wanted.addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            context.registerReceiver(events, wanted)?.let { if (it.action == Intent.ACTION_BATTERY_CHANGED) charge(it) }
            meter = HoldMeter()
            sensors?.getDefaultSensor(Sensor.TYPE_GRAVITY)?.let {
                sensors.registerListener(motion, it, SAMPLE_US, main)
            }
        }
        report()
    }

    fun stop() {
        if (!watching) return
        watching = false
        audio?.unregisterAudioDeviceCallback(outputs)
        displays?.unregisterDisplayListener(screens)
        context.unregisterReceiver(events)
        sensors?.unregisterListener(motion)
    }

    private fun charge(intent: Intent) {
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 0)
        battery = if (level >= 0 && scale > 0) level.toDouble() / scale else -1.0
    }

    /** The battery speaks up often: Dart hears only what changed. */
    private fun report() {
        if (!watching) return
        val now = mapOf(
            "routes" to routes(),
            "externalDisplay" to
                (displays?.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION).orEmpty().isNotEmpty()),
            "lowPowerMode" to (power?.isPowerSaveMode == true),
            // Negative: unknown.
            "battery" to battery,
        )
        if (now == told) return
        told = now
        onChange(now)
    }

    private fun routes(): List<String> {
        val manager = audio ?: return emptyList()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val film = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build()
            return FilmHapticsAround.routes(manager.getAudioDevicesForAttributes(film).map { it.type }, exact = true)
        }
        return FilmHapticsAround.routes(manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type }, exact = false)
    }

    private companion object {
        const val SAMPLE_US = 100_000
    }
}
