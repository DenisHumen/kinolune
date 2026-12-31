// SPDX-License-Identifier: MPL-2.0

package app.kinolune.player

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SubtitleFontsTest {
    private val cmap = byteArrayOf(1, 2, 3, 4)

    /** A font with a `cmap` and a `name` table of one family, [tail] bytes after it. */
    private fun font(family: String, tail: Int = 3, nameVersion: Int = 0): ByteArray {
        val text = family.toByteArray(Charsets.UTF_16BE)
        val name = ByteBuffer.allocate(6 + 12 + text.size)
        for (v in intArrayOf(nameVersion, 1, 18, 3, 1, 0x409, 1, text.size, 0)) name.putShort(v.toShort())
        name.put(text)
        val out = ByteBuffer.allocate(44 + cmap.size + name.capacity() + tail)
        out.putInt(0x00010000).putShort(2).putShort(0).putShort(0).putShort(0)
        out.put("cmap".toByteArray()).putInt(0).putInt(44).putInt(cmap.size)
        out.put("name".toByteArray()).putInt(0).putInt(44 + cmap.size).putInt(name.capacity())
        out.put(cmap).put(name.array())
        return out.array()
    }

    private fun families(font: ByteArray): List<String> {
        val b = ByteBuffer.wrap(font)
        val table = b.getInt(28 + 8)
        val strings = table + b.getShort(table + 4)
        return (0 until b.getShort(table + 2)).map {
            val r = table + 6 + 12 * it
            assertEquals(3, b.getShort(r).toInt())
            assertEquals(1, b.getShort(r + 6).toInt())
            String(font, strings + b.getShort(r + 10), b.getShort(r + 8).toInt(), Charsets.UTF_16BE)
        }
    }

    @Test
    fun `the font keeps its name and gets the others`() {
        val source = font("Roboto")
        val out = SubtitleFonts.withFamilies(source, SubtitleFonts.FALLBACK_FAMILIES)!!
        assertEquals(listOf("Roboto") + SubtitleFonts.FALLBACK_FAMILIES, families(out))
        // Everything but the entry of the name table is where it was.
        assertArrayEquals(source.copyOfRange(0, 36), out.copyOfRange(0, 36))
        assertArrayEquals(source.copyOfRange(44, source.size), out.copyOfRange(44, source.size))
        assertEquals(0, ByteBuffer.wrap(out).getInt(36) % 4)
        assertEquals(out.size, (ByteBuffer.wrap(out).let { it.getInt(36) + it.getInt(40) } + 3) / 4 * 4)
    }

    @Test
    fun `not a font it understands`() {
        assertNull(SubtitleFonts.withFamilies(ByteArray(0), listOf("A")))
        assertNull(SubtitleFonts.withFamilies("ttcf and more bytes".toByteArray(), listOf("A")))
        assertNull(SubtitleFonts.withFamilies(font("Roboto", nameVersion = 1), listOf("A")))
        val cut = ByteArrayOutputStream().apply { write(font("Roboto"), 0, 50) }.toByteArray()
        assertNull(SubtitleFonts.withFamilies(cut, listOf("A")))
    }
}
