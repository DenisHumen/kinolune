// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

/**
 * The video track a file has although Media3 shows none (BUG-209): its extractors leave out a track of a codec they
 * do not know (ProRes in MOV, FFV1 in MKV…), so the file looks like sound only. Read from the header of a Matroska
 * or an MP4/MOV file; other containers are not looked into.
 */
internal object ContainerVideo {
    private const val ID_TRACKS = 0x1654AE6BL
    private const val ID_TRACK_ENTRY = 0xAEL
    private const val ID_TRACK_TYPE = 0x83L
    private const val ID_CODEC_ID = 0x86L
    private const val TYPE_VIDEO = 1L

    /** Pictures of the chapters in audiobooks and music, not a film. */
    private val STILLS = setOf("jpeg", "png ")
    private const val MAX_BOXES = 1024
    private const val WINDOW = 64 * 1024

    /** Codec of the first video track as the container names it (`apcn`, `V_FFV1`); null without one. */
    fun codec(source: MkvAttachments.Source): String? {
        val start = source.read(0, 8)
        if (start.size < 8) return null
        return if (u32(start, 0) == MkvAttachments.ID_EBML) matroska(source) else mp4(windowed(source))
    }

    /** The boxes are small and close together: one read of the file serves many. */
    private fun windowed(source: MkvAttachments.Source): MkvAttachments.Source {
        var at = 0L
        var window = ByteArray(0)
        return MkvAttachments.Source { position, length ->
            if (position < at || position + length > at + window.size) {
                window = source.read(position, WINDOW)
                at = position
            }
            val from = (position - at).toInt()
            window.copyOfRange(from, minOf(from + length, window.size))
        }
    }

    private fun matroska(source: MkvAttachments.Source): String? {
        val r = MkvAttachments.Reader(source)
        val ebml = r.header(0)?.takeIf { it.size >= 0 } ?: return null
        val segment = r.header(ebml.dataStart + ebml.size)?.takeIf { it.id == MkvAttachments.ID_SEGMENT } ?: return null
        var at = segment.dataStart
        for (i in 0 until MkvAttachments.MAX_TOP_LEVEL) {
            val e = r.header(at) ?: return null
            if (e.id == ID_TRACKS) return track(r, e)
            if (e.id == MkvAttachments.ID_CLUSTER || e.size < 0) return null
            at = e.dataStart + e.size
        }
        return null
    }

    private fun track(r: MkvAttachments.Reader, tracks: MkvAttachments.Element): String? {
        for (entry in r.children(tracks)) {
            if (entry.id != ID_TRACK_ENTRY) continue
            val fields = r.children(entry).toList()
            if (fields.none { it.id == ID_TRACK_TYPE && r.uint(it) == TYPE_VIDEO }) continue
            return fields.firstOrNull { it.id == ID_CODEC_ID }?.let(r::string) ?: "unknown"
        }
        return null
    }

    // ---- MP4 and MOV: moov / trak / mdia / (hdlr, minf / stbl / stsd) ------------------------------------------

    private class Box(val type: String, val start: Long, val end: Long)

    private fun mp4(source: MkvAttachments.Source): String? {
        val moov = boxes(source, 0, Long.MAX_VALUE).firstOrNull { it.type == "moov" } ?: return null
        for (trak in children(source, moov, "trak")) {
            val mdia = children(source, trak, "mdia").firstOrNull() ?: continue
            val hdlr = children(source, mdia, "hdlr").firstOrNull() ?: continue
            if (type(source.read(hdlr.start + 8, 4)) != "vide") continue
            val stsd = children(source, mdia, "minf").firstOrNull()
                ?.let { children(source, it, "stbl").firstOrNull() }
                ?.let { children(source, it, "stsd").firstOrNull() }
            // Version and flags, entry count, then the size and the type of the first entry.
            val codec = stsd?.let { type(source.read(it.start + 12, 4)) } ?: "unknown"
            if (codec !in STILLS) return codec
        }
        return null
    }

    private fun children(source: MkvAttachments.Source, parent: Box, type: String): Sequence<Box> =
        boxes(source, parent.start, parent.end).filter { it.type == type }

    private fun boxes(source: MkvAttachments.Source, from: Long, end: Long): Sequence<Box> = sequence {
        var at = from
        for (i in 0 until MAX_BOXES) {
            if (at >= end) break
            val head = source.read(at, 16)
            if (head.size < 8) break
            val type = type(head.copyOfRange(4, 8)) ?: break
            var header = 8
            var size = u32(head, 0)
            if (size == 1L && head.size == 16) {
                header = 16
                size = (u32(head, 8) shl 32) or u32(head, 12)
            }
            // 0 is "to the end of the file".
            val next = if (size == 0L) end else at + size
            if (next < at + header) break
            yield(Box(type, at + header, minOf(next, end)))
            at = next
        }
    }

    private fun type(bytes: ByteArray): String? =
        bytes.takeIf { b -> b.size == 4 && b.all { it in 0x20..0x7E } }?.toString(Charsets.US_ASCII)

    private fun u32(b: ByteArray, at: Int): Long =
        (0 until 4).fold(0L) { v, i -> (v shl 8) or (b[at + i].toLong() and 0xFF) }
}
