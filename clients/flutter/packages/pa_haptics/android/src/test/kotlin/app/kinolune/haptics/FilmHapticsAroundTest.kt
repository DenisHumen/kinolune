// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import android.media.AudioDeviceInfo
import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FilmHapticsAroundTest {
    @Test
    fun theDeviceThatPlaysTheFilm() {
        fun one(type: Int) = FilmHapticsAround.routes(listOf(type), exact = true)
        assertEquals(listOf("speaker"), one(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER))
        assertEquals(listOf("headphones"), one(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP))
        assertEquals(listOf("headphones"), one(AudioDeviceInfo.TYPE_WIRED_HEADSET))
        assertEquals(listOf("display"), one(AudioDeviceInfo.TYPE_HDMI))
        assertEquals(listOf("cast"), one(AudioDeviceInfo.TYPE_REMOTE_SUBMIX))
        assertEquals(listOf("other"), one(AudioDeviceInfo.TYPE_USB_DEVICE))
    }

    @Test
    fun anOldAndroidListsAllThatIsConnected() {
        val phone = listOf(
            AudioDeviceInfo.TYPE_BUILTIN_EARPIECE,
            AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
            AudioDeviceInfo.TYPE_TELEPHONY,
        )
        assertEquals(listOf("speaker"), FilmHapticsAround.routes(phone, exact = false))
        assertEquals(
            listOf("headphones"),
            FilmHapticsAround.routes(phone + AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, exact = false),
        )
    }

    private fun second(meter: HoldMeter, turn: Double, z: Double = 1.0): Map<String, Any> {
        var out: Map<String, Any>? = null
        for (i in 0..10) {
            assertNull(out)
            val angle = Math.toRadians(if (i % 2 == 0) turn else -turn)
            out = meter.add(9.81 * sin(angle), 0.0, 9.81 * cos(angle) * z, i * 100_000_000L)
        }
        return out!!
    }

    @Test
    fun aHandIsNeverStill() {
        val hand = second(HoldMeter(), turn = 0.5)
        assertEquals(1.0, hand["seconds"] as Double, 1e-9)
        assertEquals(0.5, hand["tilt"] as Double, 0.1)
        val table = second(HoldMeter(), turn = 0.0)
        assertTrue((table["tilt"] as Double) < 0.01)
        assertEquals("the screen looks up", false, table["faceDown"])
        assertEquals(true, second(HoldMeter(), turn = 0.0, z = -1.0)["faceDown"])
    }
}
