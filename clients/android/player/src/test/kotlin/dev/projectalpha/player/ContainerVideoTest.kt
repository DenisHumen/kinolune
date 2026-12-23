// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** BUG-209: the video track Media3 leaves out of a file, from the header of an MP4/MOV or a Matroska file. */
class ContainerVideoTest {
    private var reads = 0

    private fun codec(file: ByteArray) = ContainerVideo.codec { position, length ->
        reads++
        if (position >= file.size) ByteArray(0)
        else file.copyOfRange(position.toInt(), minOf(file.size.toLong(), position + length).toInt())
    }

    @Test
    fun proresAfterTheMediaData() {
        val file = box("ftyp", "qt  ".toByteArray()) + box("mdat", ByteArray(300_000)) +
            box("moov", box("mvhd", ByteArray(100)), trak("soun", "mp4a"), trak("vide", "apcn"))
        assertEquals("apcn", codec(file))
        assertTrue("$reads reads", reads <= 4)
    }

    @Test
    fun longBoxSize() {
        val data = ByteArray(1_000)
        val long = byteArrayOf(0, 0, 0, 1) + "mdat".toByteArray() + int(0) + int(16 + data.size) + data
        assertEquals("apch", codec(box("ftyp") + long + box("moov", trak("vide", "apch"))))
    }

    @Test
    fun soundAndChapterPicturesAreNotAVideo() {
        assertNull(codec(box("ftyp") + box("moov", trak("soun", "mp4a"), trak("vide", "jpeg"))))
        assertNull(codec(box("ftyp") + box("mdat", ByteArray(10))))
    }

    @Test
    fun matroska() {
        fun entry(type: Int, codec: String) = ebml(0xAE, ebml(0x83, byteArrayOf(type.toByte())) + ebml(0x86, codec.toByteArray()))
        fun file(tracks: ByteArray) = ebml(0x1A45DFA3, ByteArray(4)) +
            ebml(0x18538067, ebml(0x1549A966, ByteArray(9)) + ebml(0x1654AE6B, tracks) + ebml(0x1F43B675, ByteArray(50)))
        assertEquals("V_FFV1", codec(file(entry(2, "A_FLAC") + entry(1, "V_FFV1"))))
        assertNull(codec(file(entry(2, "A_FLAC"))))
    }

    @Test
    fun brokenOrOtherFiles() {
        assertNull(codec(ByteArray(0)))
        assertNull(codec(ByteArray(1_000) { 0x47 }))
        assertNull(codec(ByteArray(1_000)))
        // Cut in the middle of the header.
        val file = box("ftyp") + box("moov", trak("vide", "apcn"))
        for (n in file.indices) codec(file.copyOf(n))
    }

    // ---- Tiny writers ----------------------------------------------------------------------------------------

    private fun trak(handler: String, codec: String) = box(
        "trak",
        box("tkhd", ByteArray(84)),
        box(
            "mdia",
            box("hdlr", ByteArray(8) + handler.toByteArray() + ByteArray(12)),
            box("minf", box("stbl", box("stsd", ByteArray(4) + int(1) + box(codec, ByteArray(70))))),
        ),
    )

    private fun box(type: String, vararg data: ByteArray): ByteArray {
        val body = data.fold(ByteArray(0)) { a, b -> a + b }
        return int(8 + body.size) + type.toByteArray() + body
    }

    private fun int(v: Int) = ByteArray(4) { (v ushr (24 - 8 * it)).toByte() }

    private fun ebml(id: Long, data: ByteArray): ByteArray {
        val idBytes = (3 downTo 0).map { (id ushr (8 * it)).toByte() }.dropWhile { it == 0.toByte() }.toByteArray()
        return idBytes + byteArrayOf((0x10 or (data.size ushr 24)).toByte()) + int(data.size).copyOfRange(1, 4) + data
    }
}
