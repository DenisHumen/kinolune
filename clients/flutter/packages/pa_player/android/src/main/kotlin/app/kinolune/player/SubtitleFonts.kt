// SPDX-License-Identifier: MPL-2.0

package app.kinolune.player

import java.nio.ByteBuffer

/**
 * BUG-632: a font that also answers to other family names.
 *
 * libass without a system font provider has one fallback family (`sub-font`), and no single system font has every
 * letter: Noto Sans CJK has only the Russian part of Cyrillic (no «і», «ї», «є», «ґ»), Noto Naskh Arabic has no
 * Latin. Inside one family libass looks for a font letter by letter, so Roboto with the names of the other fallback
 * families added gives them the letters they lack.
 */
internal object SubtitleFonts {
    /** The families `SubtitleFontDir.fallbackFamily` (Dart) can choose. */
    val FALLBACK_FAMILIES = listOf(
        "Noto Sans CJK JP",
        "Noto Sans CJK SC",
        "Noto Sans CJK TC",
        "Noto Sans CJK KR",
        "Noto Naskh Arabic",
        "Noto Sans Hebrew",
        "Noto Sans Thai",
    )

    private const val NAME = 0x6E616D65 // 'name'
    private const val RECORD = 12

    /**
     * [font] (one TrueType/OpenType font, not a collection) with [families] added to its family names, or null if it
     * is not such a font. The new `name` table goes to the end of the file; everything else stays where it was.
     */
    fun withFamilies(font: ByteArray, families: List<String>): ByteArray? = try {
        addFamilies(font, families)
    } catch (e: IndexOutOfBoundsException) {
        null // A broken font.
    }

    private fun addFamilies(font: ByteArray, families: List<String>): ByteArray? {
        val b = ByteBuffer.wrap(font)
        val magic = b.getInt(0)
        if (magic != 0x00010000 && magic != 0x4F54544F /* OTTO */) return null
        val entry = (0 until u16(b, 4)).map { 12 + 16 * it }.firstOrNull { b.getInt(it) == NAME } ?: return null
        val table = b.getInt(entry + 8)
        // Version 1 has language tags after the records.
        if (u16(b, table) != 0) return null
        val length = b.getInt(entry + 12)
        val count = u16(b, table + 2)
        val strings = u16(b, table + 4)
        val oldStrings = font.copyOfRange(table + strings, table + length)

        val names = families.map { it.toByteArray(Charsets.UTF_16BE) }
        val records = count + names.size
        val header = 6 + records * RECORD
        val size = header + oldStrings.size + names.sumOf { it.size }
        val at = (font.size + 3) / 4 * 4
        val out = ByteBuffer.wrap(font.copyOf(at + (size + 3) / 4 * 4))
        out.putInt(entry + 8, at)
        out.putInt(entry + 12, size)

        out.position(at)
        out.putShort(0)
        out.putShort(records.toShort())
        out.putShort(header.toShort())
        // Old strings keep their offsets, the new ones follow them.
        out.put(font, table + 6, count * RECORD)
        var offset = oldStrings.size
        for (name in names) {
            for (v in intArrayOf(3, 1, 0x409, 1, name.size, offset)) out.putShort(v.toShort())
            offset += name.size
        }
        if (offset > 0xFFFF || header > 0xFFFF) return null
        out.put(oldStrings)
        for (name in names) out.put(name)
        return out.array()
    }

    private fun u16(b: ByteBuffer, at: Int): Int = b.getShort(at).toInt() and 0xFFFF
}
