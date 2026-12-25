// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-011: what the engines put into the statistics (PLAY-010). The
// parts without Apple frameworks also run on Linux.

@testable import AlphaPlayerKit
import Foundation
import PACore
import XCTest

final class PlaybackStatsTests: XCTestCase {
    private func read(_ properties: [String: String], source: SourceKind? = .network, drawsSDR: Bool = false) -> PlaybackStats {
        MPVStats(property: { properties[$0] }).read(
            videoCodec: "hevc", audioCodec: "eac3", bufferedMs: 5000, source: source, stalls: 2, drawsSDR: drawsSDR
        )
    }

    private let film = [
        "mpv-version": "mpv v0.41.0", "file-format": "mkv", "hwdec-current": "videotoolbox",
        "current-tracks/video/codec-profile": "Main 10", "video-params/w": "3840", "video-params/h": "2160",
        "video-params/gamma": "pq", "video-params/hw-pixelformat": "p010", "video-params/max-cll": "1000.000000",
        "video-params/max-fall": "400.000000", "container-fps": "23.976024", "frame-drop-count": "3",
        "decoder-frame-drop-count": "0", "audio-codec-name": "eac3", "audio-out-params/format": "floatp",
        "audio-params/channel-count": "6", "audio-out-params/channel-count": "2", "audio-params/samplerate": "48000",
        "video-bitrate": "20000000", "audio-bitrate": "640000", "time-pos": "12.5", "cache-speed": "4000000",
    ]

    func testMPVPropertiesFillTheModel() {
        let stats = read(film)
        XCTAssertEqual(stats.engine, "libmpv 0.41.0")
        XCTAssertEqual(stats.container, "mkv")
        XCTAssertEqual(stats.videoProfile, "Main 10")
        XCTAssertEqual(stats.videoWidth, 3840)
        XCTAssertEqual(stats.videoHeight, 2160)
        XCTAssertEqual(stats.videoFps ?? 0, 23.976, accuracy: 0.001)
        XCTAssertEqual(stats.videoBitDepth, 10)
        XCTAssertEqual(stats.dynamicRange, .hdr10)
        XCTAssertEqual(stats.maxCll, 1000)
        XCTAssertEqual(stats.maxFall, 400)
        XCTAssertEqual(stats.hwDecoding, true)
        XCTAssertEqual(stats.hwDecoder, "videotoolbox")
        XCTAssertEqual(stats.droppedFrames, 3)
        XCTAssertEqual(stats.decoderDroppedFrames, 0)
        XCTAssertEqual(stats.audioPath, .decoded)
        XCTAssertEqual(stats.audioPassthrough, false)
        XCTAssertEqual(stats.audioChannels, 6)
        XCTAssertEqual(stats.audioOutputChannels, 2)
        XCTAssertEqual(stats.audioSampleRate, 48000)
        XCTAssertEqual(stats.bitrateBps, 20_640_000)
        XCTAssertEqual(stats.networkBps, 32_000_000)
        XCTAssertEqual(stats.stalls, 2)
        XCTAssertNil(stats.outputRange, "nobody said what goes out")
        XCTAssertEqual(read(film, drawsSDR: true).outputRange, .sdr)
    }

    func testMPVStatsStayConsistent() {
        XCTAssertNil(read(film, source: .local).networkBps)

        var sdr = film
        sdr["video-params/gamma"] = "bt.1886"
        XCTAssertEqual(read(sdr).dynamicRange, .sdr)
        XCTAssertNil(read(sdr).maxCll)

        // A profile that plays as its ordinary layer is not Dolby Vision.
        var vision = film
        vision["current-tracks/video/dolby-vision-profile"] = "4"
        XCTAssertEqual(read(vision).dynamicRange, .hdr10)
        XCTAssertNil(read(vision).dvProfile)
        vision["current-tracks/video/dolby-vision-profile"] = "8"
        XCTAssertEqual(read(vision).dynamicRange, .dolbyVision8)
        XCTAssertEqual(read(vision).dvProfile, 8)

        // The first packets are not the bitrate yet: size over duration.
        var early = film
        early["time-pos"] = "0.2"
        XCTAssertNil(read(early).bitrateBps)
        early["file-size"] = "9000000000"
        early["duration"] = "7200"
        XCTAssertEqual(read(early).bitrateBps, 10_000_000)

        var software = film
        software["hwdec-current"] = "no"
        software["video-params/h"] = nil
        software["audio-out-params/format"] = "spdif-eac3"
        XCTAssertEqual(read(software).hwDecoding, false)
        XCTAssertNil(read(software).hwDecoder)
        XCTAssertNil(read(software).videoWidth, "sizes come in pairs")
        XCTAssertEqual(read(software).audioPath, .passthrough)
        XCTAssertEqual(read(software).audioPassthrough, true)
    }

    func testMPVNames() {
        let depths: [String: UInt8] = [
            "yuv420p": 8, "nv12": 8, "yuv420p10": 10, "yuv420p10le": 10, "yuv444p12": 12, "p010": 10, "p210": 10, "gbrp10": 10,
        ]
        for (format, depth) in depths { XCTAssertEqual(MPVStats.bitDepth(format), depth, format) }
        XCTAssertNil(MPVStats.bitDepth(nil))
        XCTAssertNil(MPVStats.bitDepth("videotoolbox"))
        XCTAssertEqual(MPVStats.container("mov,mp4,m4a,3gp,3g2,mj2"), "mp4")
        XCTAssertEqual(MPVStats.container("mpegts"), "mpegts")
        XCTAssertNil(MPVStats.container(nil))
        XCTAssertEqual(MPVStats.engine(nil), "libmpv")
        XCTAssertEqual(MPVStats.source(uri: "/media/a.mkv"), .local)
        XCTAssertEqual(MPVStats.source(uri: "file:///media/a.mkv"), .local)
        XCTAssertEqual(MPVStats.source(uri: "http://127.0.0.1:1/token/a.mkv"), .network)
        XCTAssertEqual(MPVStats.source(uri: MPVEDL.uri(parts: ["file:///a.avi", "file:///b.avi"])), .local)
        XCTAssertEqual(MPVStats.source(uri: MPVEDL.uri(parts: ["http://h/a.avi", "http://h/b.avi"])), .network)
    }

    /// The Flutter OSD gets every field with the names of the core.
    func testTheJSONCarriesTheModel() throws {
        let json = read(film).jsonObject
        XCTAssertTrue(JSONSerialization.isValidJSONObject(json))
        XCTAssertEqual(json["dynamic_range"] as? String, "hdr10")
        XCTAssertEqual(json["video_profile"] as? String, "Main 10")
        XCTAssertEqual(json["video_bit_depth"] as? UInt8, 10)
        XCTAssertEqual(json["source"] as? String, "network")
        XCTAssertEqual(json["stalls"] as? UInt32, 2)
        XCTAssertNil(json["dv_profile"], "unknown values are left out")
        var seven = read(film)
        seven.dvFelLost = true
        XCTAssertEqual(seven.jsonObject["dv_fel_lost"] as? Bool, true)
    }

    func testProfilesHaveTheNamesOfFFmpeg() {
        XCTAssertEqual(VideoStreamFacts.profileName(codec: "hevc", profile: 2), "Main 10")
        XCTAssertEqual(VideoStreamFacts.profileName(codec: "h264", profile: 100), "High")
        XCTAssertEqual(VideoStreamFacts.profileName(codec: "h264", profile: 578), "Constrained Baseline")
        XCTAssertEqual(VideoStreamFacts.profileName(codec: "av1", profile: 0), "Main")
        XCTAssertEqual(VideoStreamFacts.profileName(codec: "vp9", profile: 2), "Profile 2")
        XCTAssertNil(VideoStreamFacts.profileName(codec: "hevc", profile: -99))
        XCTAssertNil(VideoStreamFacts.profileName(codec: nil, profile: 1))
    }

    func testConfigurationBoxes() {
        var hevc = [UInt8](repeating: 0, count: 23)
        hevc[0] = 1
        hevc[1] = 0x22 // high tier, Main 10
        hevc[17] = 0xFA // reserved bits, 10 bit
        let main10 = VideoStreamFacts.configuration(codec: "hevc", record: hevc)
        XCTAssertEqual(main10.profile, "Main 10")
        XCTAssertEqual(main10.bitDepth, 10)

        let high = VideoStreamFacts.configuration(codec: "h264", record: [1, 100, 0, 40, 0xFF])
        XCTAssertEqual(high.profile, "High")
        XCTAssertEqual(high.bitDepth, 8)
        let high10 = VideoStreamFacts.configuration(codec: "h264", record: [1, 110, 0, 40, 0xFF])
        XCTAssertEqual(high10.profile, "High 10")
        XCTAssertNil(high10.bitDepth)
        XCTAssertEqual(VideoStreamFacts.configuration(codec: "h264", record: [1, 66, 0xC0, 30]).profile, "Constrained Baseline")
        XCTAssertNil(VideoStreamFacts.configuration(codec: "hevc", record: [1, 2]).profile)
    }

    func testLightLevelsAndSystemOutput() {
        let levels = VideoStreamFacts.lightLevel([0x03, 0xE8, 0, 0])
        XCTAssertEqual(levels.maxCLL, 1000)
        XCTAssertNil(levels.maxFALL, "zero is unknown")
        XCTAssertNil(VideoStreamFacts.lightLevel([]).maxCLL)

        XCTAssertEqual(VideoStreamFacts.systemOutput(.hdr10, displayShowsHDR: false), .sdr)
        XCTAssertNil(VideoStreamFacts.systemOutput(.hdr10, displayShowsHDR: true))
        XCTAssertNil(VideoStreamFacts.systemOutput(.sdr, displayShowsHDR: false))
        XCTAssertNil(VideoStreamFacts.systemOutput(nil, displayShowsHDR: false))
    }

    /// The choice of the core reaches Swift with what this device can do.
    func testTheChoiceOfTheCore() {
        let hdr = AppleMediaFacts(container: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "hevc", hdr: ["hdr10"], audioFormats: ["aac"])
        let all: [EngineKind] = [.avFoundation, .videoToolbox, .mpv]
        let choice = AppleEngines.choose(hdr, hosted: all, ownEngine: false)
        XCTAssertEqual(choice.engines, [.avFoundation, .mpv])
        XCTAssertEqual(choice.reason, .systemHdr)
        XCTAssertFalse(choice.details.isEmpty)
        XCTAssertEqual(AppleEngines.choose(hdr, hosted: [.videoToolbox, .mpv], ownEngine: true).engines, [.videoToolbox, .mpv])
        XCTAssertEqual(AppleEngines.choose(AppleMediaFacts(), hosted: all, ownEngine: false).engines, [.mpv])
        XCTAssertEqual(appleMediaFactsFromJson(json: "{}"), AppleMediaFacts())
    }

    #if canImport(AVFoundation)
    /// The counter of the system lives as long as the renderer.
    func testDroppedFramesAreCountedPerFile() {
        let dropped = DroppedFrames()
        XCTAssertEqual(dropped.count(item: 1), 0)
        dropped.add(4, item: 1)
        dropped.add(6, item: 1)
        XCTAssertEqual(dropped.count(item: 1), 6)
        XCTAssertEqual(dropped.count(item: 2), 0, "a new file")
        dropped.add(7, item: 1)
        dropped.add(9, item: 2)
        XCTAssertEqual(dropped.count(item: 2), 2, "a late answer for the file before does not count")
        // Drops nobody asked about before the next file was opened.
        dropped.begin(item: 3, at: 50)
        XCTAssertEqual(dropped.count(item: 3), 0)
        dropped.add(51, item: 3)
        XCTAssertEqual(dropped.count(item: 3), 1)
    }
    #endif
}
