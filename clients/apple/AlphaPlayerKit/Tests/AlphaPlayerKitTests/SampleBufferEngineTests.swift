// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: our own engine against the PlayerEngine contract of the core,
// on the same MKV fixtures as libmpv, and the parts that need no media.

#if canImport(AVFoundation)
@testable import AlphaPlayerKit
import AVFoundation
import Foundation
import PACore
import PAFFmpeg
import XCTest

/// Contract harness over a real `SampleBufferEngine`: `advance(ms)` waits
/// until the playback clock has moved `ms × rate`, or playback left that line.
final class SampleBufferHarness: PlayerEngineHarness, @unchecked Sendable {
    let player = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: true) { print("[own] \($0)") })
    private let fx: ContractFixture

    init(fixture: ContractFixture) {
        fx = fixture
    }

    func engine() -> PlayerEngine { player }
    func fixture() -> ContractFixture { fx }

    func advance(ms: UInt64) {
        player.settle(timeout: 60)
        guard ms > 0 else { return }
        let start = player.state()
        let wallStart = Date()
        guard start.loaded, start.playing, let from = player.playbackClockMs else {
            Thread.sleep(forTimeInterval: Double(ms) / 1000)
            player.settle(timeout: 60)
            return
        }
        let target = from + Double(ms) * start.rate
        waitUntil(timeout: max(30, Double(ms) / 1000 * 15), poll: 0.02) {
            let s = player.state()
            let left = !s.loaded || !s.playing || s.completed || s.error != nil || s.playlistIndex != start.playlistIndex
            let clock = player.playbackClockMs ?? from
            return Date().timeIntervalSince(wallStart) >= Double(ms) / 1000 && (left || clock >= target || clock + 500 < from)
        }
        player.settle(timeout: 60)
    }
}

final class SampleBufferEngineContractTests: XCTestCase {
    private func run(_ name: String) throws {
        let harness = try SampleBufferHarness(fixture: TestMedia.contractFixture())
        defer { try? harness.player.closeEngine() }
        if let failure = playerEngineContractRun(name: name, harness: harness) {
            XCTFail("\(name): \(failure)")
        }
    }

    func testKind() {
        XCTAssertEqual(SampleBufferEngine().kind(), .videoToolbox)
    }

    func testOpenLoadsItem() throws { try run("open_loads_item") }
    func testOpenAtStartPosition() throws { try run("open_at_start_position") }
    func testOpenPaused() throws { try run("open_paused") }
    func testOpenBrokenSource() throws { try run("open_broken_source") }
    func testCommandsNeedOpenItem() throws { try run("commands_need_open_item") }
    func testPlayPause() throws { try run("play_pause") }
    func testSeekClamps() throws { try run("seek_clamps") }
    func testRate() throws { try run("rate") }
    func testVolume() throws { try run("volume") }
    func testSelectTracks() throws { try run("select_tracks") }
    func testExternalSubtitle() throws { try run("external_subtitle") }
    func testEndOfPlaylist() throws { try run("end_of_playlist") }
    func testPlaylistAdvanceAndJump() throws { try run("playlist_advance_and_jump") }
    func testRepeatOne() throws { try run("repeat_one") }
    func testStats() throws { try run("stats") }
    func testClose() throws { try run("close") }
}

final class SampleBufferEngineMediaTests: XCTestCase {
    private func play(_ url: URL, at ms: UInt64 = 0) throws -> SampleBufferEngine {
        let engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: true) { print("[own] \($0)") })
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: url.absoluteString, title: nil)], index: 0, startPositionMs: ms, play: true
        ))
        waitUntil(timeout: 60) { engine.state().loaded || engine.state().error != nil }
        return engine
    }

    /// A hidden app: the sound and the clock go on, the picture comes back
    /// from the same decoder, and a film may end meanwhile.
    func testHiddenAppPlaysOnWithoutThePicture() throws {
        let engine = try play(TestMedia.directory("PA_PLAYER_FIXTURES").appendingPathComponent("contract-1.mkv"))
        defer { try? engine.closeEngine() }
        XCTAssertNil(engine.state().error)
        let path = engine.videoPath
        engine.setVideoSuspended(true)
        let hiddenAt = try XCTUnwrap(engine.playbackClockMs)
        XCTAssertTrue(waitUntil(timeout: 10) { (engine.playbackClockMs ?? 0) > hiddenAt + 1500 })
        XCTAssertFalse(engine.state().buffering)

        // Seeking from the lock screen does not wait for a picture.
        try engine.seek(positionMs: 500)
        XCTAssertTrue(engine.settle())
        XCTAssertTrue(waitUntil(timeout: 10) { (engine.playbackClockMs ?? 0) > 1000 })

        engine.setVideoSuspended(false)
        XCTAssertTrue(engine.settle())
        XCTAssertEqual(engine.videoPath, path)
        let shownAt = try XCTUnwrap(engine.playbackClockMs)
        XCTAssertTrue(waitUntil(timeout: 10) { (engine.playbackClockMs ?? 0) > shownAt + 500 })
        XCTAssertNotEqual(engine.displayLayer.status, .failed)
        XCTAssertNil(engine.state().error)

        engine.setVideoSuspended(true)
        try engine.seek(positionMs: engine.state().durationMs - 400)
        XCTAssertTrue(waitUntil(timeout: 10) { engine.state().completed })
    }

    /// Every MKV of QA-002 opens and its clock moves, whatever decodes it.
    func testQAMediaMKVsPlay() throws {
        let dir = try TestMedia.directory("PA_QA_MEDIA")
        let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "mkv" }
            .sorted { $0.path < $1.path }
        XCTAssertFalse(files.isEmpty, "no MKV files in \(dir.path)")
        for file in files {
            let name = file.path.replacingOccurrences(of: dir.path + "/", with: "")
            let engine = try play(file)
            defer { try? engine.closeEngine() }
            XCTAssertNil(engine.state().error, "\(name): \(String(describing: engine.state().error))")
            guard engine.state().loaded else { continue }
            let from = engine.playbackClockMs ?? 0
            waitUntil(timeout: 20) { (engine.playbackClockMs ?? 0) >= from + 400 || engine.state().completed }
            XCTAssertTrue((engine.playbackClockMs ?? 0) >= from + 400 || engine.state().completed, "\(name) plays")
            let stats = try engine.stats()
            print("\(name): \(stats.videoCodec ?? "-") \(stats.hwDecoding == true ? "vt" : "ffmpeg") "
                + "\(String(describing: stats.dynamicRange)) / \(stats.audioCodec ?? "-") \(stats.audioChannels ?? 0)")
        }
    }

    /// The text of an embedded track that is chosen while its line runs.
    func testEmbeddedSubtitleText() throws {
        let dir = try TestMedia.directory("PA_PLAYER_FIXTURES")
        let engine = try play(dir.appendingPathComponent("contract-1.mkv"), at: 1_500)
        defer { try? engine.closeEngine() }
        let shown = Shown()
        engine.setSubtitleTextHandler { shown.set($0) }
        try engine.setSubtitleTrack(id: "s0")
        waitUntil(timeout: 10) { shown.text == "Embedded subtitle" }
        XCTAssertEqual(shown.text, "Embedded subtitle")
        try engine.seek(positionMs: 5_500)
        waitUntil(timeout: 10) { shown.text == "Second line" }
        XCTAssertEqual(shown.text, "Second line")
        try engine.setSubtitleTrack(id: nil)
        XCTAssertNil(shown.text)
    }

    /// BUG-265: pictures the layer would show lying down or combed go to
    /// the second engine; the same frames without that play here.
    func testTurnedAndInterlacedPicturesGoToTheSecondEngine() throws {
        let dir = try TestMedia.directory("PA_PLAYER_FIXTURES")
        for name in ["rotated.mp4", "interlaced.mkv"] {
            let file = dir.appendingPathComponent(name)
            let engine = try play(file)
            defer { try? engine.closeEngine() }
            guard case .Source? = engine.state().error else {
                XCTFail("\(name): \(engine.state())")
                continue
            }

            let mpv = try MPVEngine(configuration: .headless)
            let both = FallbackEngine(first: SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: true) { _ in })) { mpv }
            defer { try? both.closeEngine() }
            // It learns of the refusal only while somebody listens.
            both.setListener(listener: EngineEventHub())
            try both.openMedia(request: OpenRequest(
                items: [MediaSource(uri: file.absoluteString, title: nil)], index: 0, startPositionMs: 0, play: true
            ))
            XCTAssertTrue(waitUntil(timeout: 60) { mpv.state().loaded }, name)
            XCTAssertTrue(both.current === mpv, name)
        }
        for name in ["contract-1.mp4", "progressive.mkv"] {
            let engine = try play(dir.appendingPathComponent(name))
            defer { try? engine.closeEngine() }
            XCTAssertNil(engine.state().error, name)
            XCTAssertTrue(engine.state().loaded, name)
        }
    }

    private final class Shown: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        var text: String? { lock.withLock { value } }
        func set(_ text: String?) { lock.withLock { value = text } }
    }
}

final class SampleBufferFormatTests: XCTestCase {
    private static let codecs = ["h264", "hevc", "av1", "vp9", "truehd", "eac3", "dts"].reduce(into: [String: UnsafeMutablePointer<CChar>]()) {
        $0[$1] = strdup($1)
    }

    private func stream(_ codec: String, depth: Int32 = 8, chroma: Int32 = 420, transfer: Int32 = 1) -> PAFFStream {
        var stream = PAFFStream()
        stream.codec = UnsafePointer(Self.codecs[codec]!)
        stream.bit_depth = depth
        stream.chroma = chroma
        stream.color_transfer = transfer
        stream.extradata = UnsafePointer(UnsafeMutablePointer<UInt8>.allocate(capacity: 1))
        stream.extradata_size = 1
        return stream
    }

    func testWhatTheChipDecodes() {
        XCTAssertEqual(SampleBufferFormats.path(stream("h264")), .hardware)
        XCTAssertEqual(SampleBufferFormats.path(stream("h264", depth: 10)), .software, "Hi10P")
        XCTAssertEqual(SampleBufferFormats.path(stream("hevc", depth: 10)), .hardware)
        XCTAssertEqual(SampleBufferFormats.path(stream("hevc", depth: 10, chroma: 422)), .software)
        XCTAssertEqual(SampleBufferFormats.path(stream("av1", depth: 10), hardwareAV1: false), .software)
        XCTAssertEqual(SampleBufferFormats.path(stream("av1", depth: 10), hardwareAV1: true), .hardware)
        XCTAssertEqual(SampleBufferFormats.path(stream("vp9")), .software)
    }

    /// BUG-265.
    func testWhatTheLayerCannotShow() {
        var turned = stream("h264")
        XCTAssertNil(SampleBufferFormats.unshown(turned))
        for degrees: Int32 in [90, -90, 180] {
            turned.rotation = degrees
            XCTAssertNotNil(SampleBufferFormats.unshown(turned))
        }
        var combed = stream("h264", depth: 10)
        XCTAssertNil(SampleBufferFormats.unshown(combed))
        combed.interlaced = true
        XCTAssertNotNil(SampleBufferFormats.unshown(combed))
        var chip = stream("h264")
        chip.interlaced = true
        XCTAssertNil(SampleBufferFormats.unshown(chip), "libmpv would not join them either")
    }

    /// BUG-265: an ASS file in Windows-1251 reaches libass in UTF-8.
    func testOldASSFile() throws {
        let text = "[Script Info]\nScriptType: v4.00+\n\n[Events]\nDialogue: 0,0:00:00.00,0:00:04.00,Default,,0,0,0,,Ёлки-палки\n"
        let data = try XCTUnwrap(text.data(using: .windowsCP1251))
        guard case let .styled(styled) = try SampleBufferEngine.parse(data, "a.ass") else { return XCTFail("not ASS") }
        XCTAssertEqual(String(data: styled, encoding: .utf8), text)
    }

    func testDynamicRange() {
        XCTAssertEqual(SampleBufferFormats.dynamicRange(stream("hevc")), .sdr)
        XCTAssertEqual(SampleBufferFormats.dynamicRange(stream("hevc", transfer: 16)), .hdr10)
        XCTAssertEqual(SampleBufferFormats.dynamicRange(stream("hevc", transfer: 18)), .hlg)
        var seven = stream("hevc", transfer: 16)
        seven.has_dovi = true
        seven.dovi_profile = 7
        XCTAssertEqual(SampleBufferFormats.dynamicRange(seven), .hdr10, "the base layer of profile 7")
        XCTAssertNil(SampleBufferFormats.playedDolbyVision(seven))
    }

    /// PLAY-APL-008: Atmos in E-AC-3 goes to the receiver, in TrueHD it is
    /// lost with the decoding.
    func testSoundObjects() {
        var truehd = stream("truehd")
        truehd.channels = 8
        XCTAssertNil(SampleBufferFormats.objects(truehd, passthrough: false, channelsOut: 8))
        truehd.lossless_objects = true
        XCTAssertEqual(SampleBufferFormats.objects(truehd, passthrough: false, channelsOut: 0),
                       .lost(format: "Dolby Atmos", channels: 8))
        var dts = stream("dts")
        dts.lossless_objects = true
        XCTAssertEqual(SampleBufferFormats.objects(dts, passthrough: false, channelsOut: 6),
                       .lost(format: "DTS:X", channels: 6))
        var eac3 = stream("eac3")
        eac3.atmos = true
        XCTAssertEqual(SampleBufferFormats.objects(eac3, passthrough: true, channelsOut: 0), .kept)
        XCTAssertEqual(SampleBufferFormats.objects(eac3, passthrough: false, channelsOut: 6),
                       .lost(format: "Dolby Atmos", channels: 6))
    }

    func testAnnexB() {
        let input: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 9, 9]
        XCTAssertEqual(SampleBufferFormats.nalUnits(annexB: input), [[0x67, 1, 2], [0x68, 3], [0x65, 9, 9]])
        XCTAssertEqual([UInt8](VideoFeeder.lengthPrefixed(Data(input))),
                       [0, 0, 0, 3, 0x67, 1, 2, 0, 0, 0, 2, 0x68, 3, 0, 0, 0, 3, 0x65, 9, 9])
        XCTAssertFalse(paff_is_annexb([1, 0x64, 0, 0x28], 4))
    }

    func testColors() {
        let hdr = SampleBufferFormats.colorExtensions(primaries: 9, transfer: 16, matrix: 9, fullRange: false)
        XCTAssertEqual(hdr[kCMFormatDescriptionExtension_TransferFunction] as! CFString?,
                       kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ)
        XCTAssertEqual(hdr[kCMFormatDescriptionExtension_ColorPrimaries] as! CFString?, kCMFormatDescriptionColorPrimaries_ITU_R_2020)
        let unknown = SampleBufferFormats.colorExtensions(primaries: 2, transfer: 2, matrix: 2, fullRange: false)
        XCTAssertNil(unknown[kCMFormatDescriptionExtension_ColorPrimaries], "unspecified: the system decides")
    }

    func testPCMSpeakers() throws {
        // 7.1: FL FR FC LFE BL BR SL SR.
        let format = try XCTUnwrap(SampleBufferFormats.pcm(sampleRate: 48_000, channels: 8, mask: 0x63F))
        let layout = try XCTUnwrap(CMAudioFormatDescriptionGetChannelLayout(format, sizeOut: nil))
        XCTAssertEqual(layout.pointee.mChannelBitmap.rawValue, 0x63F)
        XCTAssertEqual(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mChannelsPerFrame, 8)
    }
}
#endif
