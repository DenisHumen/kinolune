// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-002: the framework-free parts of AVPlayerEngine. Also runs on
// Linux (scripts/linux-dev-test.sh).

@testable import AlphaPlayerKit
import PACore
import XCTest

final class AVPlayerSupportTests: XCTestCase {
    /// BUG-808: a server that is gone, and a slow one.
    func testNothingArrives() {
        var watch = ArrivalWatch()
        let start = Date()
        func lost(_ seconds: Double, _ end: Double, waiting: Bool = true) -> Bool {
            watch.lost(waiting: waiting, end: end, now: start + seconds)
        }
        XCTAssertFalse(lost(0, 16, waiting: false))
        XCTAssertFalse(lost(100, 16, waiting: false), "it plays what is there")
        XCTAssertFalse(lost(102, 16))
        XCTAssertFalse(lost(128, 16))
        XCTAssertFalse(lost(129, 16.5), "a little came")
        XCTAssertFalse(lost(158, 16.5))
        XCTAssertTrue(lost(159, 16.5))
    }

    func testFourCC() {
        XCTAssertEqual(AVMediaNames.fourCC(0x6176_6331), "avc1")
        XCTAssertEqual(AVMediaNames.fourCC(0x6563_2D33), "ec-3")
        XCTAssertEqual(AVMediaNames.fourCC(0x0000_0001), "0x00000001")
    }

    func testCodecNamesUseFFmpegSpelling() {
        let expected = [
            "avc1": "h264", "hvc1": "hevc", "hev1": "hevc", "dvh1": "hevc", "dvhe": "hevc", "dvav": "h264",
            "av01": "av1", "dav1": "av1", "apcn": "prores", "mp4a": "aac", "ac-3": "ac3", "ec-3": "eac3",
            "ec+3": "eac3", "alac": "alac", "fLaC": "flac", ".mp3": "mp3", "lpcm": "pcm", "opus": "opus",
            "wvtt": "webvtt", "tx3g": "mov_text", "c608": "eia_608",
        ]
        for (fourCC, name) in expected {
            XCTAssertEqual(AVMediaNames.codec(fourCC: fourCC), name, fourCC)
        }
        XCTAssertNil(AVMediaNames.codec(fourCC: "zzzz"))
        XCTAssertTrue(AVMediaNames.isDolbyVision(fourCC: "dvh1"))
        XCTAssertFalse(AVMediaNames.isDolbyVision(fourCC: "hvc1"))
    }

    func testContainerFromURI() {
        XCTAssertEqual(AVMediaNames.container(uri: "https://media.example/videos/1/master.m3u8?api_key=x"), "hls")
        XCTAssertEqual(AVMediaNames.container(uri: "file:///media/Movie.MP4"), "mp4")
        XCTAssertEqual(AVMediaNames.container(uri: "/media/clip.mov"), "mov")
        XCTAssertNil(AVMediaNames.container(uri: "http://127.0.0.1:4000/stream/abc"))
    }

    /// dvcC of a profile 8.1 stream: version 1.0, profile 8, level 6,
    /// RPU + BL, compatibility 1 (HDR10).
    func testDolbyVisionRecordProfile81() throws {
        let bits: UInt16 = 8 << 9 | 6 << 3 | 0b101
        let record: [UInt8] = [1, 0, UInt8(bits >> 8), UInt8(bits & 0xFF), 1 << 4, 0, 0, 0]
        let config = try XCTUnwrap(DolbyVisionConfiguration(record: record))
        XCTAssertEqual(config.versionMajor, 1)
        XCTAssertEqual(config.profile, 8)
        XCTAssertEqual(config.level, 6)
        XCTAssertTrue(config.rpuPresent)
        XCTAssertFalse(config.enhancementLayerPresent)
        XCTAssertTrue(config.baseLayerPresent)
        XCTAssertEqual(config.compatibilityID, 1)
        XCTAssertEqual(config.dynamicRange, .dolbyVision8)
    }

    func testDolbyVisionProfilesToDynamicRange() throws {
        func config(profile: UInt16, compatibility: UInt8) throws -> DolbyVisionConfiguration {
            let bits = profile << 9 | 0b111
            return try XCTUnwrap(DolbyVisionConfiguration(record: [1, 0, UInt8(bits >> 8), UInt8(bits & 0xFF), compatibility << 4]))
        }
        XCTAssertEqual(try config(profile: 5, compatibility: 0).dynamicRange, .dolbyVision5)
        XCTAssertEqual(try config(profile: 7, compatibility: 6).dynamicRange, .dolbyVision7)
        XCTAssertEqual(try config(profile: 8, compatibility: 4).dynamicRange, .dolbyVision8)
        XCTAssertEqual(try config(profile: 10, compatibility: 0).dynamicRange, .dolbyVision5)
        XCTAssertEqual(try config(profile: 10, compatibility: 1).dynamicRange, .dolbyVision8)
        XCTAssertNil(DolbyVisionConfiguration(record: [1, 0, 0, 0]))
    }

    func testDynamicRangeClassification() throws {
        XCTAssertEqual(AVDynamicRange.classify(transfer: .sdr, dolbyVision: nil, dolbyVisionSampleEntry: false), .sdr)
        XCTAssertEqual(AVDynamicRange.classify(transfer: .pq, dolbyVision: nil, dolbyVisionSampleEntry: false), .hdr10)
        XCTAssertEqual(AVDynamicRange.classify(transfer: .hlg, dolbyVision: nil, dolbyVisionSampleEntry: false), .hlg)
        // dvh1 without a readable record: the common streaming profile.
        XCTAssertEqual(AVDynamicRange.classify(transfer: .pq, dolbyVision: nil, dolbyVisionSampleEntry: true), .dolbyVision8)
        let p5 = try XCTUnwrap(DolbyVisionConfiguration(record: [1, 0, 5 << 1, 0, 0]))
        XCTAssertEqual(AVDynamicRange.classify(transfer: .sdr, dolbyVision: p5, dolbyVisionSampleEntry: false), .dolbyVision5)
    }

    func testTrackIDs() {
        XCTAssertEqual(AVTrackID.audio(0).string, "a0")
        XCTAssertEqual(AVTrackID.subtitle(12).string, "s12")
        XCTAssertEqual(AVTrackID.sidecar(1).string, "x1")
        XCTAssertEqual(AVTrackID("a3"), .audio(3))
        XCTAssertEqual(AVTrackID("s0"), .subtitle(0))
        XCTAssertEqual(AVTrackID("x2"), .sidecar(2))
        for bad in ["", "a", "b1", "a-1", "a01", "no-such-track", "s1x"] {
            XCTAssertNil(AVTrackID(bad), bad)
        }
    }

    func testRateRules() throws {
        for good in [0.5, 1.0, 1.5, 2.0] {
            XCTAssertNoThrow(try AVPlaybackRules.checkRate(good), "\(good)")
        }
        for bad in [0.0, -1.0, Double.nan, Double.infinity] {
            XCTAssertThrowsError(try AVPlaybackRules.checkRate(bad)) {
                guard case .InvalidArgument? = $0 as? EngineError else { return XCTFail("\(bad): \($0)") }
            }
        }
        XCTAssertThrowsError(try AVPlaybackRules.checkRate(4)) {
            guard case .Unsupported? = $0 as? EngineError else { return XCTFail("\($0)") }
        }
    }

    func testVolumeHasNoBoost() throws {
        XCTAssertEqual(try AVPlaybackRules.appliedVolume(0), 0)
        XCTAssertEqual(try AVPlaybackRules.appliedVolume(50), 50)
        XCTAssertEqual(try AVPlaybackRules.appliedVolume(250), 100, "clamped to unity, as the contract allows")
        XCTAssertThrowsError(try AVPlaybackRules.appliedVolume(-1))
        XCTAssertThrowsError(try AVPlaybackRules.appliedVolume(.nan))
    }

    func testMillisecondsAndBufferedEnd() {
        XCTAssertEqual(AVPlaybackRules.milliseconds(1.2345), 1_235)
        XCTAssertEqual(AVPlaybackRules.milliseconds(-1), 0)
        XCTAssertEqual(AVPlaybackRules.milliseconds(.infinity), 0)
        let ranges: [(startMs: UInt64, endMs: UInt64)] = [(0, 4_000), (10_000, 20_000)]
        XCTAssertEqual(AVPlaybackRules.bufferedEnd(positionMs: 1_000, ranges: ranges, durationMs: 30_000), 4_000)
        XCTAssertEqual(AVPlaybackRules.bufferedEnd(positionMs: 6_000, ranges: ranges, durationMs: 30_000), 6_000)
        // A range that starts just after the playhead (after a seek) counts.
        XCTAssertEqual(AVPlaybackRules.bufferedEnd(positionMs: 9_700, ranges: ranges, durationMs: 30_000), 20_000)
        XCTAssertEqual(AVPlaybackRules.bufferedEnd(positionMs: 15_000, ranges: ranges, durationMs: 18_000), 18_000)
        // Live (no duration): no clamp.
        XCTAssertEqual(AVPlaybackRules.bufferedEnd(positionMs: 15_000, ranges: ranges, durationMs: 0), 20_000)
    }
}
