// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import dev.projectalpha.core.AfrStatus
import dev.projectalpha.core.AudioPath
import dev.projectalpha.core.DynamicRange
import dev.projectalpha.core.SourceKind
import dev.projectalpha.display.HdrType
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class Media3StatsTest {
    private fun hdrStatic(maxCll: Int, maxFall: Int): ByteArray {
        val b = ByteBuffer.allocate(25).order(ByteOrder.LITTLE_ENDIAN)
        b.put(0)
        repeat(10) { b.putShort(1000) }
        b.putShort(maxCll.toShort())
        b.putShort(maxFall.toShort())
        return b.array()
    }

    private fun video(
        codecs: String = "hvc1.2.4.L153.B0",
        mime: String = MimeTypes.VIDEO_H265,
        transfer: Int = C.COLOR_TRANSFER_ST2084,
        staticInfo: ByteArray? = hdrStatic(1000, 400),
        bitDepth: Int = Format.NO_VALUE,
    ) = Format.Builder()
        .setSampleMimeType(mime)
        .setContainerMimeType(MimeTypes.VIDEO_MATROSKA)
        .setCodecs(codecs)
        .setWidth(3840)
        .setHeight(2160)
        .setFrameRate(23.976f)
        .setAverageBitrate(40_000_000)
        .setColorInfo(
            ColorInfo.Builder()
                .setColorSpace(C.COLOR_SPACE_BT2020)
                .setColorTransfer(transfer)
                .setColorRange(C.COLOR_RANGE_LIMITED)
                .setHdrStaticInfo(staticInfo)
                .setLumaBitdepth(bitDepth)
                .build(),
        )
        .build()

    private val eac3 = Format.Builder()
        .setSampleMimeType(MimeTypes.AUDIO_E_AC3_JOC)
        .setContainerMimeType(MimeTypes.VIDEO_MATROSKA)
        .setChannelCount(6)
        .setSampleRate(48_000)
        .setAverageBitrate(768_000)
        .build()

    private fun input(
        video: Format? = video(),
        audio: Format? = eac3,
        uri: String = "http://127.0.0.1:41234/tok/smb/movie.mkv",
        bitstream: Boolean? = false,
        displayFps: Float? = 23.976f,
        displayFpsAtOpen: Float? = 60f,
        displayHdr: Set<HdrType>? = setOf(HdrType.HDR10, HdrType.HLG),
        afrOff: Boolean = false,
    ) = Media3StatsInput(
        engineVersion = "1.11.1",
        video = video,
        audio = audio,
        uri = uri,
        live = false,
        videoDecoder = "c2.amlogic.hevc.decoder",
        droppedFrames = 3,
        decoderDroppedFrames = 1,
        audioBitstream = bitstream,
        audioOutputChannels = 2,
        bufferedMs = 12_000,
        bufferTargetMs = 50_000,
        networkBps = 90_000_000,
        stalls = 1,
        displayWidth = 3840,
        displayHeight = 2160,
        displayFps = displayFps,
        displayFpsAtOpen = displayFpsAtOpen,
        displayHdr = displayHdr,
        afrOff = afrOff,
    )

    @Test
    fun fillsTheWholeModelForAnHdr10Remux() {
        val s = Media3Stats.build(input())
        assertEquals("Media3 1.11.1", s.engine)
        assertEquals("matroska", s.container)
        assertEquals("hevc", s.videoCodec)
        assertEquals("Main 10", s.videoProfile)
        assertEquals(3840u, s.videoWidth)
        assertEquals(2160u, s.videoHeight)
        assertEquals(23.976, s.videoFps!!, 0.001)
        assertEquals(10.toUByte(), s.videoBitDepth)
        assertEquals(DynamicRange.HDR10, s.dynamicRange)
        assertEquals(1000u, s.maxCll)
        assertEquals(400u, s.maxFall)
        assertNull(s.dvProfile)
        assertEquals(true, s.hwDecoding)
        assertEquals("c2.amlogic.hevc.decoder", s.hwDecoder)
        assertEquals(3uL, s.droppedFrames)
        assertEquals(1uL, s.decoderDroppedFrames)
        assertEquals(40_768_000uL, s.bitrateBps)
        assertEquals(DynamicRange.HDR10, s.outputRange)
        assertEquals(AfrStatus.SWITCHED, s.afr)
        assertEquals(AudioPath.DECODED, s.audioPath)
        assertEquals(false, s.audioPassthrough)
        assertEquals(6u, s.audioChannels)
        assertEquals(2u, s.audioOutputChannels)
        assertEquals(48_000u, s.audioSampleRate)
        assertEquals(SourceKind.NETWORK, s.source)
        assertEquals(90_000_000uL, s.networkBps)
        assertEquals(50_000uL, s.bufferTargetMs)
        assertEquals(1u, s.stalls)
    }

    @Test
    fun dolbyVisionByProfile() {
        val p8 = video(codecs = "dvhe.08.06", mime = MimeTypes.VIDEO_DOLBY_VISION)
        val s = Media3Stats.build(input(video = p8, displayHdr = setOf(HdrType.DOLBY_VISION, HdrType.HDR10)))
        assertEquals(DynamicRange.DOLBY_VISION8, s.dynamicRange)
        assertEquals(8.toUByte(), s.dvProfile)
        assertEquals(DynamicRange.DOLBY_VISION8, s.outputRange)
        assertEquals("Dolby Vision 8", s.videoProfile)
        // On an HDR10-only TV the base layer goes out as HDR10; on an SDR TV the device tone-maps.
        assertEquals(DynamicRange.HDR10, Media3Stats.build(input(video = p8)).outputRange)
        assertEquals(DynamicRange.SDR, Media3Stats.build(input(video = p8, displayHdr = emptySet())).outputRange)
        assertEquals(DynamicRange.DOLBY_VISION5, Media3Stats.dynamicRange(video(codecs = "dvh1.05.06")))
        assertEquals(DynamicRange.DOLBY_VISION7, Media3Stats.dynamicRange(video(codecs = "dvhe.07.06")))
    }

    @Test
    fun sdrHasNoHdrMetadata() {
        val h264 = video(codecs = "avc1.640028", mime = MimeTypes.VIDEO_H264, transfer = C.COLOR_TRANSFER_SDR)
        val s = Media3Stats.build(input(video = h264, displayHdr = null))
        assertEquals(DynamicRange.SDR, s.dynamicRange)
        assertEquals(DynamicRange.SDR, s.outputRange)
        assertEquals("High", s.videoProfile)
        assertEquals(8.toUByte(), s.videoBitDepth)
        assertNull(s.maxCll)
        assertNull(s.maxFall)
        // HDR input with an unknown display: the output is unknown, not guessed.
        assertNull(Media3Stats.build(input(displayHdr = null)).outputRange)
    }

    @Test
    fun hdrStaticInfoIsReadOnlyWhenPresent() {
        assertEquals(1000 to 400, Media3Stats.hdrStaticInfo(video()))
        assertNull(Media3Stats.hdrStaticInfo(video(staticInfo = hdrStatic(0, 0))))
        assertNull(Media3Stats.hdrStaticInfo(video(staticInfo = null)))
        assertEquals(12.toUByte(), Media3Stats.build(input(video = video(bitDepth = 12))).videoBitDepth)
    }

    @Test
    fun profilesFromCodecs() {
        fun p(codecs: String) = Media3Stats.videoProfile(video(codecs = codecs))
        assertEquals("Main", p("hev1.1.6.L93.B0"))
        assertEquals("Main 10", p("hvc1.A2.4.L153"))
        assertEquals("Baseline", p("avc1.42E01E"))
        assertEquals("High 10", p("avc1.6E0028"))
        assertEquals("Main", p("av01.0.08M.10"))
        assertEquals("Profile 2", p("vp09.02.10.10"))
        assertNull(p("mp4v.20.9"))
    }

    @Test
    fun afrStates() {
        assertEquals(AfrStatus.OFF, Media3Stats.afr(true, 23.976, 60.0, 60.0))
        assertEquals(AfrStatus.MATCHED, Media3Stats.afr(false, 25.0, 50.0, 50.0))
        assertEquals(AfrStatus.SWITCHED, Media3Stats.afr(false, 23.976, 23.976, 59.94))
        assertEquals(AfrStatus.UNSUPPORTED, Media3Stats.afr(false, 23.976, 60.0, 60.0))
        assertNull(Media3Stats.afr(false, null, 60.0, 60.0))
        assertTrue(Media3Stats.fits(23.976, 47.952))
        assertFalse(Media3Stats.fits(23.976, 24.0))
        assertFalse(Media3Stats.fits(60.0, 30.0))
    }

    @Test
    fun audioPaths() {
        val pcm = Format.Builder().setSampleMimeType(MimeTypes.AUDIO_RAW).build()
        assertEquals(AudioPath.PASSTHROUGH, Media3Stats.audioPath(eac3, true))
        assertEquals(AudioPath.DECODED, Media3Stats.audioPath(eac3, false))
        assertEquals(AudioPath.LPCM, Media3Stats.audioPath(pcm, false))
        assertNull(Media3Stats.audioPath(eac3, null))
        assertNull(Media3Stats.audioPath(null, true))
        val passthrough = Media3Stats.build(input(bitstream = true))
        assertEquals(true, passthrough.audioPassthrough)
        assertEquals(AudioPath.PASSTHROUGH, passthrough.audioPath)
    }

    @Test
    fun sourcesAndNetworkSpeed() {
        assertEquals(SourceKind.LOCAL, Media3Stats.sourceKind("file:///sdcard/a.mkv", false))
        assertEquals(SourceKind.LOCAL, Media3Stats.sourceKind("content://media/external/video/1", false))
        assertEquals(SourceKind.LOCAL, Media3Stats.sourceKind("/sdcard/a.mkv", false))
        assertEquals(SourceKind.NETWORK, Media3Stats.sourceKind("http://127.0.0.1:5000/t/a.mkv", false))
        assertEquals(SourceKind.SERVER, Media3Stats.sourceKind("https://jellyfin.home:8920/Videos/1/stream", false))
        assertEquals(SourceKind.LIVE, Media3Stats.sourceKind("https://video.example/live.m3u8", true))
        assertNull(Media3Stats.sourceKind(null, false))
        // No network speed for a local file, whatever the meter says.
        assertNull(Media3Stats.build(input(uri = "file:///sdcard/a.mkv")).networkBps)
    }

    @Test
    fun audioOnlyAndUnknownsStayNull() {
        val s = Media3Stats.build(input(video = null, displayFps = null, displayFpsAtOpen = null))
        assertNull(s.videoCodec)
        assertNull(s.videoWidth)
        assertNull(s.dynamicRange)
        assertNull(s.outputRange)
        assertNull(s.afr)
        assertEquals("matroska", s.container)
        assertEquals(768_000uL, s.bitrateBps)
        assertNull(Media3Stats.build(input(video = null, audio = null)).bitrateBps)
    }

    @Test
    fun containerNames() {
        fun c(mime: String) = Media3Stats.containerName(Format.Builder().setContainerMimeType(mime).build())
        assertEquals("mp4", c(MimeTypes.VIDEO_MP4))
        assertEquals("webm", c(MimeTypes.VIDEO_WEBM))
        assertEquals("mpegts", c(MimeTypes.VIDEO_MP2T))
        assertEquals("hls", c(MimeTypes.APPLICATION_M3U8))
        assertNull(Media3Stats.containerName(null))
    }
}
