// SPDX-License-Identifier: MPL-2.0
package app.kinolune.player.audio

import android.media.AudioFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BitPerfectChoiceTest {
    private fun dac(vararg formats: DacFormat, rates: List<Int> = listOf(44100, 48000, 96000)) =
        formats.flatMap { f -> rates.map { DacMode(f.encoding, it, stereo = true, bitPerfect = true) } }

    @Test
    fun theNumbersAreAndroids() {
        assertEquals(AudioFormat.ENCODING_PCM_16BIT, DacFormat.S16.encoding)
        assertEquals(AudioFormat.ENCODING_PCM_24BIT_PACKED, DacFormat.S24.encoding)
        assertEquals(AudioFormat.ENCODING_PCM_32BIT, DacFormat.S32.encoding)
    }

    @Test
    fun theNarrowestFormatThatKeepsEveryBit() {
        val all = dac(DacFormat.S32, DacFormat.S24, DacFormat.S16)
        assertEquals(DacFormat.S16, BitPerfectChoice.pick(all, 44100, 16)?.second)
        assertEquals(DacFormat.S32, BitPerfectChoice.pick(all, 96000, 32)?.second)
        assertEquals(DacFormat.S24, BitPerfectChoice.pick(dac(DacFormat.S16, DacFormat.S24), 96000, 32)?.second)
        assertEquals(DacFormat.S24, BitPerfectChoice.pick(dac(DacFormat.S24), 44100, 16)?.second)
        // The place is that of the mode with the right rate.
        assertEquals(7, BitPerfectChoice.pick(all, 48000, 16)?.first)
    }

    @Test
    fun neverAnotherRateFewerBitsOrAMixer() {
        assertNull(BitPerfectChoice.pick(dac(DacFormat.S16, DacFormat.S32), 192000, 16))
        assertNull(BitPerfectChoice.pick(dac(DacFormat.S16), 48000, 32))
        val modes = dac(DacFormat.S16)
        assertNull(BitPerfectChoice.pick(modes.map { it.copy(bitPerfect = false) }, 44100, 16))
        assertNull(BitPerfectChoice.pick(modes.map { it.copy(stereo = false) }, 44100, 16))
        assertNull(BitPerfectChoice.pick(emptyList(), 44100, 16))
    }
}
