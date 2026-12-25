// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-010: ASS, PGS and VobSub drawn by our own engine look as those of
// libmpv, against the golden frames of PLAY-006 (tools/mpv/tests/subtitles).

#if canImport(AVFoundation)
@testable import AlphaPlayerKit
import ImageIO
import PACore
import PAFFmpeg
import XCTest

final class SubtitleGoldenTests: XCTestCase {
    private static let size = CGSize(width: 640, height: 360)

    /// The y axis of a layer on this system, as `SampleBufferVideoView` has it.
    #if os(macOS)
    private static let bottomUp = true
    #else
    private static let bottomUp = false
    #endif

    /// Frames are pure functions of the file and the time, so the system
    /// fonts stay out: the ASS file carries its own.
    private func check(_ golden: String, _ media: String, at ms: UInt64, from: UInt64? = nil) throws {
        let dir = try TestMedia.directory("PA_PLAYER_FIXTURES").appendingPathComponent("subtitles")
        let engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: true) { print("[own] \($0)") })
        defer { try? engine.closeEngine() }
        let uri = dir.appendingPathComponent(media).absoluteString
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: uri, title: nil)], index: 0, startPositionMs: from ?? ms, play: false
        ))
        engine.subtitles.layOut(in: CGRect(origin: .zero, size: Self.size), scale: 1, bottomUp: Self.bottomUp)
        spin(60) { engine.state().loaded || engine.state().error != nil }
        XCTAssertNil(engine.state().error)
        try engine.setSubtitleTrack(id: "s0")
        let empty = golden.hasSuffix("-gap")
        spin(empty ? 1 : 15) { !empty && engine.subtitles.shown != nil }
        XCTAssertEqual(engine.subtitles.shown == nil, empty, "\(golden): a picture")
        if from != nil {
            let before = engine.subtitles.shown?.rect
            try engine.seek(positionMs: ms)
            spin(15) { engine.subtitles.shown?.rect != before }
        }

        let expected = try pixels(Self.golden(golden))
        let actual = try composite(engine.subtitles.layer, over: expected)
        var bad = 0, total = 0
        for i in stride(from: 0, to: expected.count, by: 4) {
            let d = (0 ..< 3).map { abs(Int(expected[i + $0]) - Int(actual[i + $0])) }.max()!
            total += d
            if d > 40 { bad += 1 }
        }
        let count = expected.count / 4
        let mean = Double(total) / Double(count)
        print("\(golden): \(bad) px over 40, mean \(mean)")
        // The limits of golden.py.
        XCTAssertLessThanOrEqual(Double(bad) / Double(count), 0.001, "\(golden): \(bad) px differ")
        XCTAssertLessThanOrEqual(mean, 0.5, golden)
    }

    func testFadeInAndSign() throws { try check("ass-fade-in", "ass.mkv", at: 600) }
    func testDialogueAndSign() throws { try check("ass-dialogue-sign", "ass.mkv", at: 1_000) }
    /// The sign of 0.5 s still stands there.
    func testKaraoke() throws { try check("ass-karaoke", "ass.mkv", at: 2_600, from: 1_000) }
    func testPGS() throws { try check("pgs-event1", "pgs.mkv", at: 1_000) }
    func testPGSGap() throws { try check("pgs-gap", "pgs.mkv", at: 1_750) }
    func testPGSSecond() throws { try check("pgs-event2", "pgs.mkv", at: 2_500) }
    func testVobSub() throws { try check("vobsub-event1", "vobsub.mkv", at: 1_000) }
    func testVobSubThird() throws { try check("vobsub-event3", "vobsub.mkv", at: 4_000) }

    /// A jump into a picture that began 3.5 s earlier.
    func testLongPictureAfterSeek() throws {
        let dir = try TestMedia.directory("PA_PLAYER_FIXTURES").appendingPathComponent("subtitles")
        let engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: true))
        defer { try? engine.closeEngine() }
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: dir.appendingPathComponent("pgs-long.mkv").absoluteString, title: nil)],
            index: 0, startPositionMs: 4_900, play: false
        ))
        engine.subtitles.layOut(in: CGRect(origin: .zero, size: Self.size), scale: 1, bottomUp: Self.bottomUp)
        spin(60) { engine.state().loaded }
        try engine.setSubtitleTrack(id: "s0")
        try engine.seek(positionMs: 4_000)
        spin(15) { engine.subtitles.shown != nil }
        XCTAssertNotNil(engine.subtitles.shown)
    }

    /// A jump back, another track and none.
    func testSeekAndSwitchOff() throws {
        let dir = try TestMedia.directory("PA_PLAYER_FIXTURES").appendingPathComponent("subtitles")
        let engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: true))
        defer { try? engine.closeEngine() }
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: dir.appendingPathComponent("pgs.mkv").absoluteString, title: nil)],
            index: 0, startPositionMs: 4_000, play: false
        ))
        engine.subtitles.layOut(in: CGRect(origin: .zero, size: Self.size), scale: 1, bottomUp: Self.bottomUp)
        spin(60) { engine.state().loaded }
        try engine.setSubtitleTrack(id: "s0")
        spin(15) { engine.subtitles.shown != nil }
        let third = try XCTUnwrap(engine.subtitles.shown).rect
        try engine.seek(positionMs: 1_000)
        spin(15) { engine.subtitles.shown.map { $0.rect != third } ?? false }
        XCTAssertNotEqual(engine.subtitles.shown?.rect, third)
        // Later subtitles: at 1 s the line of 0.5 s is not there yet.
        engine.setSubtitleDelay(milliseconds: 700)
        spin(15) { engine.subtitles.shown == nil }
        XCTAssertNil(engine.subtitles.shown)
        engine.setSubtitleDelay(milliseconds: 0)
        spin(15) { engine.subtitles.shown != nil }
        XCTAssertNotNil(engine.subtitles.shown)
        try engine.setSubtitleTrack(id: nil)
        spin(15) { engine.subtitles.shown == nil }
        XCTAssertNil(engine.subtitles.shown)
    }

    // MARK: Pictures

    /// Waits with the main queue running: the layer changes there.
    private func spin(_ timeout: TimeInterval, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private static func golden(_ name: String) throws -> CGImage {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 6 { root.deleteLastPathComponent() }
        let file = root.appendingPathComponent("tools/mpv/tests/subtitles/testdata/golden/\(name).png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil), file.path)
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func context() throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: Int(Self.size.width), height: Int(Self.size.height), bitsPerComponent: 8,
                                bytesPerRow: Int(Self.size.width) * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    }

    private func bytes(_ context: CGContext) -> [UInt8] {
        Array(UnsafeRawBufferPointer(start: context.data, count: context.bytesPerRow * context.height))
    }

    /// RGBX, whatever colour space the PNG claims.
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let context = try context()
        context.draw(image.copy(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? image, in: CGRect(origin: .zero, size: Self.size))
        return bytes(context)
    }

    /// The layer over the flat colour of the test film.
    private func composite(_ layer: CALayer, over golden: [UInt8]) throws -> [UInt8] {
        let context = try context()
        let color = golden.prefix(3).map { CGFloat($0) / 255 }
        context.setFillColor(CGColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1))
        context.fill(CGRect(origin: .zero, size: Self.size))
        if !Self.bottomUp {
            context.translateBy(x: 0, y: Self.size.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        return bytes(context)
    }
}

final class SubtitlePlacementTests: XCTestCase {
    private func picture(canvas: CGSize, rect: CGRect, fills: Bool) throws -> SubtitlePicture {
        var raw = PAFFSubtitlePicture()
        (raw.x, raw.y, raw.width, raw.height) = (Int32(rect.minX), Int32(rect.minY), Int32(rect.width), Int32(rect.height))
        // Freed with the image by paff_free, which is free() here.
        raw.bgra = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(rect.width * rect.height) * 4)
        raw.bgra.initialize(repeating: 0, count: Int(rect.width * rect.height) * 4)
        return try XCTUnwrap(SubtitlePicture(raw, canvas: canvas, fills: fills))
    }

    /// Blu-ray subtitles of a film without its black bars keep their shape.
    func testBluRayOverCroppedFilm() throws {
        let shown = try picture(canvas: CGSize(width: 1920, height: 1080), rect: CGRect(x: 860, y: 900, width: 200, height: 90), fills: false)
        let frame = shown.frame(in: CGRect(x: 0, y: 140, width: 1920, height: 800))
        XCTAssertEqual(frame.midX, 960, accuracy: 0.01)
        XCTAssertEqual(frame.width / frame.height, 200.0 / 90, accuracy: 0.001)
        XCTAssertGreaterThan(frame.minY, 140)
        XCTAssertLessThan(frame.maxY, 940)
    }

    /// DVD pixels are not square: the canvas takes the shape of the film.
    func testVobSubFillsFilm() throws {
        let shown = try picture(canvas: CGSize(width: 720, height: 576), rect: CGRect(x: 0, y: 0, width: 720, height: 576), fills: true)
        XCTAssertEqual(shown.frame(in: CGRect(x: 0, y: 0, width: 1024, height: 576)), CGRect(x: 0, y: 0, width: 1024, height: 576))
    }

    func testASSFileIsStyledSidecar() throws {
        let script = Data("""
        [Script Info]
        PlayResX: 640
        PlayResY: 360
        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour
        Style: Default,Helvetica,40,&H00FFFFFF
        [Events]
        Format: Layer, Start, End, Style, Text
        Dialogue: 0,0:00:01.00,0:00:02.00,Default,Hello
        """.utf8)
        let video = CGSize(width: 640, height: 360)
        let painter = try XCTUnwrap(StyledPainter(script: script, video: video, bt709: false, demuxer: nil, stream: nil))
        guard case let .show(picture?) = painter.draw(atUs: 1_500_000, size: video) else { return XCTFail("nothing drawn") }
        XCTAssertGreaterThan(picture.rect.minY, 180)
        guard case .same = painter.draw(atUs: 1_600_000, size: video) else { return XCTFail("the same picture again") }
        guard case .show(nil) = painter.draw(atUs: 2_500_000, size: video) else { return XCTFail("not cleared") }
    }
}
#endif
