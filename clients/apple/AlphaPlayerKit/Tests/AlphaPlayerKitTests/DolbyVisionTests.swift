// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-007: Dolby Vision profile 7 as profile 8.1. The RPUs are made up:
// tools/qa/media/hdrmeta (`pa-hdrmeta rpu <profile>`) writes them with the
// dolby_vision crate; none comes from a film.

#if canImport(AVFoundation)
@testable import AlphaPlayerKit
import AVFoundation
import Foundation
import PACore
import PAFFmpeg
import XCTest

private enum Rpu {
    static let mel = data("MEL")
    static let fel = data("FEL")
    static let p81 = data("P81")
    static let p5 = data("P5")

    private static func data(_ name: String) -> Data {
        let hex = Array(hexes[name]!.utf8)
        return Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(String(decoding: hex[$0 ..< $0 + 2], as: UTF8.self), radix: 16)! })
    }

    private static let hexes: [String: String] = [
        "MEL": "7c011908090840613650af003ff801ffc00ffc001fffa000001000000d000003008000006800000400000300004000002000"
        + "0020000003000400000302000003020000030000400000200000200000344acc00006bd44acdf3f9d6384acc899400000302"
        + "0000030010000003001000000300386c4486030c14bc611c0a28000003034c7cb5fffe0000030000030000030000c0401f01"
        + "c2a200300800410a668080500000030000030000030120c07d00002000000300044120050b011000007fc000400eb3ccc880",
        "FEL": "7c011908090840613650af003ff801ffc00ffc001fffa000001000000d000003008000006800000400000302004000002004"
        + "0020010020040000030200400200100200400000200400200100344acc00006bd44acdf3f9d6384acc899400000302000003"
        + "0010000003001000000300386c4486030c14bc611c0a28000003034c7cb5fffe0000030000030000030000c0401f01c2a200"
        + "300800410a668080500000030000030000030120c07d00002000000300044120050b011000007fc000402157c6b680",
        "P81": "7c0119080908406136506f003ff801ffc00fffd0000008000006800000400000340000030200000301a2566000035ea2566f"
        + "9fceb1c256644ca00000100000030080000003008000000301c36224301860a5e308e0514000001a63e5affff00000030000"
        + "0300000300060200f80e1510300800410a668080500000030000030000030120c07d00002000000300044120050b01100000"
        + "7fc0004030e5f5b380",
        "P5": "7c01190809004061b6506f003ff801ffc00fffd0000008000006800000400000340000030200000301a2000031f06912000f"
        + "c5b04432000010bea57000000300008000000300800000042b9fea3fea3fea342b9fea3fea3fea342b9ffff0000003000003"
        + "00000300064200f80e1510300800410a668080500000030000030000030120c07d00002000000300044120050b011000007f"
        + "c000405262abf580",
    ]
}

/// A picture as MKV rips have it: base layer, enhancement layer, RPU.
private enum Picture {
    static let slice = Data([0x26, 0x01, 0xAA, 0xBB, 0xCC])
    static let sei = Data([0x4E, 0x01, 0x05, 0x06])
    /// NAL type 63, and one of layer 1.
    static let wrapped = Data([0x7E, 0x01, 0x26, 0x01, 0xDD, 0xEE])
    static let layered = Data([0x26, 0x09, 0xDD])

    static func unit(_ nals: [Data], lengthSize: Int = 4) -> Data {
        nals.reduce(into: Data()) { out, nal in
            out.append(contentsOf: (0 ..< lengthSize).reversed().map { UInt8(truncatingIfNeeded: nal.count >> (8 * $0)) })
            out.append(nal)
        }
    }
}

final class DolbyVisionConverterTests: XCTestCase {
    private func convert(_ rpu: Data) throws -> (Data, PAFFEnhancement) {
        try XCTUnwrap(DolbyVisionConverter.toProfile81(rpu))
    }

    // MARK: RPU

    func testRpuBecomesProfile81() throws {
        let (mel, melLayer) = try convert(Rpu.mel)
        XCTAssertEqual(melLayer, PAFF_EL_MEL)
        let (fel, felLayer) = try convert(Rpu.fel)
        XCTAssertEqual(felLayer, PAFF_EL_FEL)
        // The MEL one was made of the profile 8.1 one: the way back is exact.
        XCTAssertEqual(mel, Rpu.p81)
        for rpu in [mel, fel] {
            let (again, layer) = try convert(rpu)
            XCTAssertEqual(layer, PAFF_EL_NONE, "no enhancement layer any more")
            XCTAssertEqual(again, rpu)
        }
    }

    func testRpuOfAnotherProfileIsRefused() {
        XCTAssertNil(DolbyVisionConverter.toProfile81(Rpu.p5), "its base layer is not HDR10")
    }

    /// Every cut and every changed byte is noticed; nothing crashes.
    func testDamagedRpu() {
        XCTAssertNil(DolbyVisionConverter.toProfile81(Data()))
        for rpu in [Rpu.mel, Rpu.fel] {
            for count in 0 ..< rpu.count {
                XCTAssertNil(DolbyVisionConverter.toProfile81(rpu.prefix(count)), "cut to \(count)")
            }
            // The first two bytes are the NAL header: only the type counts.
            for at in 2 ..< rpu.count {
                var damaged = rpu
                damaged[at] ^= 0x55
                XCTAssertNil(DolbyVisionConverter.toProfile81(damaged), "byte \(at)")
            }
        }
        var random = SystemRandomNumberGenerator()
        for _ in 0 ..< 2000 {
            var noise = Data((0 ..< Int.random(in: 0 ... 400, using: &random)).map { _ in UInt8.random(in: 0 ... 255, using: &random) })
            noise = Data([0x7C, 0x01, 0x19]) + noise
            XCTAssertNil(DolbyVisionConverter.toProfile81(noise))
        }
    }

    /// RPUs with wrong contents under a right checksum reach libdovi itself:
    /// it may refuse them, it must not end the player. Always the same ones.
    func testWrongContentsUnderARightChecksum() {
        var seed: UInt64 = 7
        func random(_ range: Range<Int>) -> Int {
            // SplitMix64.
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return range.lowerBound + Int((z ^ (z >> 31)) % UInt64(range.count))
        }
        var converted = 0
        for source in [Rpu.mel, Rpu.fel] {
            // The prefix, the fields, a checksum of 4 bytes, 0x80.
            let raw = Self.unescaped([UInt8](source.dropFirst(2)))
            XCTAssertEqual(Self.sealed(Array(raw.dropLast(5))), source, "the test makes RPUs as libdovi does")
            for _ in 0 ..< 10_000 {
                var fields = Array(raw.dropLast(5))
                if random(0 ..< 4) == 0 { fields.removeLast(random(0 ..< fields.count - 25)) }
                for _ in 0 ..< random(1 ..< 8) { fields[random(1 ..< fields.count)] ^= 1 << UInt8(random(0 ..< 8)) }
                if DolbyVisionConverter.toProfile81(Self.sealed(fields)) != nil { converted += 1 }
            }
        }
        print("[dv] \(converted) of 20000 changed RPUs could still be read")
    }

    private static func unescaped(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var zeros = 0
        for byte in bytes {
            if zeros >= 2, byte == 3 {
                zeros = 0
                continue
            }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }

    /// The NAL unit of these fields, with their CRC-32/MPEG-2.
    private static func sealed(_ fields: [UInt8]) -> Data {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in fields.dropFirst() {
            crc ^= UInt32(byte) << 24
            for _ in 0 ..< 8 { crc = crc & 0x8000_0000 != 0 ? (crc << 1) ^ 0x04C1_1DB7 : crc << 1 }
        }
        let sum = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: crc >> UInt32($0)) }
        var out = Data([0x7C, 0x01])
        var zeros = 0
        for byte in fields + sum + [0x80] {
            if zeros >= 2, byte <= 3 {
                out.append(3)
                zeros = 0
            }
            zeros = byte == 0 ? zeros + 1 : 0
            out.append(byte)
        }
        return out
    }

    // MARK: Access units

    func testInterleavedLayers() throws {
        for lengthSize in [2, 4] {
            let unit = Picture.unit([Picture.sei, Picture.slice, Picture.wrapped, Picture.layered, Rpu.fel], lengthSize: lengthSize)
            let converter = DolbyVisionConverter(lengthSize: lengthSize)
            let output = converter.convert(unit, keyframe: true)
            let expected = Picture.unit([Picture.sei, Picture.slice, try convert(Rpu.fel).0], lengthSize: lengthSize)
            XCTAssertEqual(output, .init(data: expected, dolbyVision: true, gaveUp: false))
            XCTAssertEqual(converter.enhancement, PAFF_EL_FEL)
            XCTAssertEqual(converter.picture, .converted(enhancementLost: true))
        }
    }

    func testRpuOfAnotherTrack() throws {
        let converter = DolbyVisionConverter(lengthSize: 4)
        let output = converter.convert(Picture.unit([Picture.slice]), rpu: Rpu.mel, keyframe: true)
        XCTAssertEqual(output.data, Picture.unit([Picture.slice, try convert(Rpu.mel).0]))
        XCTAssertEqual(converter.picture, .converted(enhancementLost: false))
    }

    func testPicturesWithoutAnRpuGetTheLastOne() throws {
        let converter = DolbyVisionConverter(lengthSize: 4)
        let good = converter.convert(Picture.unit([Picture.slice, Rpu.mel]), keyframe: true)
        var damaged = Rpu.mel
        damaged[40] ^= 1
        XCTAssertEqual(converter.convert(Picture.unit([Picture.slice, damaged]), keyframe: false), good)
        XCTAssertEqual(converter.convert(Picture.unit([Picture.slice]), keyframe: true), good, "one miss is no reason to stop")
    }

    func testWithoutAnyRpuItIsHDR10FromTheStart() {
        let converter = DolbyVisionConverter(lengthSize: 4)
        let base = Picture.unit([Picture.slice])
        XCTAssertEqual(converter.convert(Picture.unit([Picture.slice, Picture.wrapped]), keyframe: true),
                       .init(data: base, dolbyVision: false, gaveUp: true))
        XCTAssertEqual(converter.picture, .baseLayer)
        // For good: also when an RPU comes later.
        XCTAssertEqual(converter.convert(Picture.unit([Picture.slice, Rpu.mel]), keyframe: true),
                       .init(data: base, dolbyVision: false, gaveUp: false))
    }

    func testLastingLossGoesOverToHDR10AtAKeyFrame() {
        let converter = DolbyVisionConverter(lengthSize: 4)
        let lost = Picture.unit([Picture.slice])
        XCTAssertTrue(converter.convert(Picture.unit([Picture.slice, Rpu.mel]), keyframe: true).dolbyVision)
        for _ in 0 ..< DolbyVisionConverter.patience * 2 {
            XCTAssertTrue(converter.convert(lost, keyframe: false).dolbyVision, "not in the middle of a group")
        }
        XCTAssertEqual(converter.convert(lost, keyframe: true), .init(data: lost, dolbyVision: false, gaveUp: true))
        XCTAssertFalse(converter.convert(lost, keyframe: false).dolbyVision)
    }

    /// Whatever comes in, no more than the RPU is added, and nothing crashes.
    func testMalformedAccessUnits() {
        let whole = Picture.unit([Picture.sei, Picture.slice, Picture.wrapped, Rpu.fel])
        for count in 0 ... whole.count {
            for lengthSize in 1 ... 4 {
                let converter = DolbyVisionConverter(lengthSize: lengthSize)
                _ = converter.convert(whole, keyframe: true)
                let cut = whole.prefix(count)
                XCTAssertLessThanOrEqual(converter.convert(Data(cut), keyframe: false).data.count, cut.count + 4 + 1024)
                // A slice of a larger buffer has other indices.
                XCTAssertEqual(DolbyVisionConverter.baseLayer(cut.dropFirst(min(count, 4)), lengthSize: lengthSize).data,
                               DolbyVisionConverter.baseLayer(Data(cut.dropFirst(min(count, 4))), lengthSize: lengthSize).data)
            }
        }
        var random = SystemRandomNumberGenerator()
        for _ in 0 ..< 5000 {
            var unit = whole
            for _ in 0 ..< Int.random(in: 1 ... 8, using: &random) {
                unit[Int.random(in: 0 ..< unit.count, using: &random)] = UInt8.random(in: 0 ... 255, using: &random)
            }
            _ = DolbyVisionConverter(lengthSize: 4).convert(unit, keyframe: Bool.random(using: &random))
        }
        // A length that is not there: the rest goes to the decoder as it came.
        let broken = Picture.unit([Picture.slice]) + Data([0xFF, 0xFF, 0xFF, 0xFF, 1, 2])
        let (data, rpu, ok) = DolbyVisionConverter.baseLayer(broken, lengthSize: 4)
        XCTAssertEqual(data, broken)
        XCTAssertNil(rpu)
        XCTAssertFalse(ok)
    }

    /// The conversion of a large picture (100 Mbit/s: about 0.5 MB) has to be
    /// far below the 16.7 ms of a picture at 60 fps, also on a loaded machine.
    func testCostOfAPicture() {
        let slices = (0 ..< 4).map { _ in Picture.slice + Data(repeating: 0x5A, count: 128 * 1024) }
        let unit = Picture.unit(slices + [Picture.wrapped + Data(repeating: 1, count: 64 * 1024), Rpu.fel])
        let converter = DolbyVisionConverter(lengthSize: 4)
        let pictures = 500
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0 ..< pictures { _ = converter.convert(unit, keyframe: false) }
        let each = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(pictures) / 1_000_000
        print("[dv] \(unit.count) bytes: \(String(format: "%.3f", each)) ms a picture")
        XCTAssertLessThan(each, 4)
    }

    // MARK: Two tracks

    private func makeLayer() -> EnhancementTrack.Layer {
        var info = PAFFStream()
        info.index = 1
        return EnhancementTrack.Layer(info: info)
    }

    func testEnhancementTrackMatchesByTime() {
        var track = EnhancementTrack(base: 0, stream: 1)
        XCTAssertEqual(track.take(ptsUs: 0, dtsUs: 0, behind: 0, finished: false), .waiting)
        track.add(Rpu.mel, ptsUs: 80, dtsUs: 0)
        track.add(nil, ptsUs: 40, dtsUs: 40)
        XCTAssertEqual(track.take(ptsUs: 80, dtsUs: 0, behind: 0, finished: false), .found(Rpu.mel))
        XCTAssertEqual(track.take(ptsUs: 40, dtsUs: 40, behind: 0, finished: false), .missing, "it was read and had none")
        XCTAssertEqual(track.take(ptsUs: 120, dtsUs: 80, behind: 3, finished: false), .waiting)
        XCTAssertEqual(track.take(ptsUs: 120, dtsUs: 80, behind: EnhancementTrack.slack, finished: false), .missing)
        XCTAssertEqual(track.take(ptsUs: 120, dtsUs: 80, behind: 0, finished: true), .missing)
        track.restart()
        XCTAssertEqual(track.take(ptsUs: 40, dtsUs: 40, behind: 0, finished: false), .waiting, "after a seek")
    }

    func testRpuOfAnEnhancementPacket() {
        let start = Data([0, 0, 0, 1])
        let packet = start + Picture.slice + start + Rpu.fel
        XCTAssertEqual(makeLayer().rpu(in: packet), Rpu.fel, "Annex B, as on a disc")
        XCTAssertNil(makeLayer().rpu(in: start + Picture.slice))
        XCTAssertNil(makeLayer().rpu(in: Data()))
    }

    // MARK: Format

    private static let hevc = UnsafePointer(strdup("hevc")!)

    func testRecordIsProfile81() throws {
        var stream = PAFFStream()
        stream.codec = Self.hevc
        stream.width = 3840
        stream.height = 2160
        stream.fps = 23.976
        let fresh = DolbyVisionConfiguration.profile81(stream)
        XCTAssertEqual(fresh.count, 24)
        XCTAssertEqual([UInt8](fresh.prefix(5)), [1, 0, 0x10, 0x35, 0x10])
        let parsed = try XCTUnwrap(DolbyVisionConfiguration(record: [UInt8](fresh)))
        XCTAssertEqual(parsed.profile, 8)
        XCTAssertEqual(parsed.level, 6, "2160p24, worked out")
        // The level of the film is kept: profile 7, level 9.
        withUnsafeMutableBytes(of: &stream.dovi) { $0.copyBytes(from: [1, 0, 7 << 1, 9 << 3 | 0b111, 6 << 4]) }
        XCTAssertEqual(DolbyVisionConfiguration(record: [UInt8](DolbyVisionConfiguration.profile81(stream)))?.level, 9)
        XCTAssertEqual(DolbyVisionConfiguration.level(width: 7680, height: 4320, fps: 120), 10)
        XCTAssertEqual(DolbyVisionConfiguration.level(width: 1920, height: 1080, fps: 0), 3)
    }

    func testDynamicRange() {
        var seven = PAFFStream()
        seven.codec = Self.hevc
        seven.color_transfer = 16
        XCTAssertFalse(SampleBufferFormats.needsConversion(seven))
        seven.has_dovi = true
        seven.dovi_profile = 7
        withUnsafeMutableBytes(of: &seven.dovi) { $0.copyBytes(from: [1, 0, 7 << 1, 6 << 3 | 0b111, 6 << 4]) }
        XCTAssertTrue(SampleBufferFormats.needsConversion(seven))
        XCTAssertEqual(SampleBufferFormats.dynamicRange(seven), .dolbyVision7)
        seven.dovi_profile = 8
        XCTAssertFalse(SampleBufferFormats.needsConversion(seven))
    }
}

/// The samples of tools/qa/media (recipe hdr-dv-p7) through the engine. The
/// simulator shows no Dolby Vision: this proves the way to the display layer.
final class DolbyVisionMediaTests: XCTestCase {
    private func play(_ name: String) throws -> SampleBufferEngine {
        let file = try TestMedia.directory("PA_QA_MEDIA").appendingPathComponent("synthetic/hdr/\(name)")
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw XCTSkip("\(name): this FFmpeg could not make it")
        }
        let engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: true) { print("[own] \($0)") })
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: file.absoluteString, title: nil)], index: 0, startPositionMs: 0, play: true
        ))
        waitUntil(timeout: 60) { engine.state().loaded || engine.state().error != nil }
        XCTAssertNil(engine.state().error)
        waitUntil(timeout: 20) { (engine.playbackClockMs ?? 0) >= 800 || engine.state().completed }
        XCTAssertTrue((engine.playbackClockMs ?? 0) >= 800 || engine.state().completed, "\(name) plays")
        XCTAssertNotEqual(engine.displayLayer.status, .failed)
        return engine
    }

    /// The statistics say what goes out: SDR on a display without HDR, as
    /// most simulators have.
    private func shown(_ range: DynamicRange) -> DynamicRange {
        AVPlayer.eligibleForHDRPlayback ? range : .sdr
    }

    private func check(_ name: String, lost: Bool) throws {
        let engine = try play(name)
        defer { try? engine.closeEngine() }
        XCTAssertEqual(engine.dolbyVision, .converted(enhancementLost: lost))
        let stats = try engine.stats()
        XCTAssertEqual(stats.dynamicRange, .dolbyVision7)
        XCTAssertEqual(stats.dvProfile, 7)
        XCTAssertEqual(stats.dvFelLost, lost)
        XCTAssertEqual(stats.outputRange, shown(.dolbyVision8))
        let format = try XCTUnwrap(engine.displayCriteriaSource?.1)
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
        let record = try XCTUnwrap((atoms as? [String: Any])?["dvvC"] as? Data)
        XCTAssertEqual(DolbyVisionConfiguration(record: [UInt8](record))?.profile, 8)
        // After a seek too.
        try engine.seek(positionMs: 100)
        XCTAssertTrue(engine.settle())
        XCTAssertEqual(engine.dolbyVision, .converted(enhancementLost: lost))
        XCTAssertNotEqual(engine.displayLayer.status, .failed)
    }

    func testMEL() throws { try check("dv-p7-mel-hevc-1080p.mkv", lost: false) }
    func testFEL() throws { try check("dv-p7-fel-hevc-1080p.mkv", lost: true) }
    func testTwoTracks() throws { try check("dv-p7-fel-dual-hevc-1080p.m2ts", lost: true) }

    func testWithoutRpuItIsHDR10() throws {
        let engine = try play("dv-p7-no-rpu-hevc-1080p.mkv")
        defer { try? engine.closeEngine() }
        XCTAssertEqual(engine.dolbyVision, .baseLayer)
        let stats = try engine.stats()
        XCTAssertEqual(stats.dynamicRange, .dolbyVision7)
        XCTAssertEqual(stats.outputRange, shown(.hdr10))
        XCTAssertNil(stats.dvFelLost)
        let format = try XCTUnwrap(engine.displayCriteriaSource?.1)
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
        XCTAssertNil((atoms as? [String: Any])?["dvvC"], "the TV is asked for HDR10")
    }
}
#endif
