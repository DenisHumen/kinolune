// SPDX-License-Identifier: MPL-2.0
package app.kinolune.player.audio

/** How a USB DAC takes whole-number samples, by mpv's name and `AudioFormat`'s number. */
enum class DacFormat(val id: String, val encoding: Int, val bits: Int) {
    S16("s16", 2, 16), // ENCODING_PCM_16BIT
    S32("s32", 22, 32), // ENCODING_PCM_32BIT
    S24("s24", 21, 24), // ENCODING_PCM_24BIT_PACKED
}

/** One of the DAC's `AudioMixerAttributes`, without Android's classes: the choice is tested on the JVM. */
data class DacMode(val encoding: Int, val sampleRate: Int, val stereo: Boolean, val bitPerfect: Boolean)

object BitPerfectChoice {
    /**
     * The place in [modes] that takes stereo at [sampleRate] unchanged, or null: another rate would mean resampling.
     * [bits] is what the decoder gives: 16, or 32 for everything deeper. The narrowest format that keeps them all goes
     * first; 24 bits for 32 are the last resort, right for a 24-bit file.
     */
    fun pick(modes: List<DacMode>, sampleRate: Int, bits: Int): Pair<Int, DacFormat>? {
        val order = if (bits <= 16) {
            listOf(DacFormat.S16, DacFormat.S24, DacFormat.S32)
        } else {
            listOf(DacFormat.S32, DacFormat.S24)
        }
        for (format in order) {
            val at = modes.indexOfFirst {
                it.bitPerfect && it.stereo && it.sampleRate == sampleRate && it.encoding == format.encoding
            }
            if (at >= 0) return at to format
        }
        return null
    }
}
