// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-014: our engine as the Flutter app drives it: commands and
// messages, no window and no sound.

#if canImport(AVKit) && canImport(MediaPlayer) && !os(tvOS)
import AVFoundation
import AlphaPlayerKit
import PACore
import XCTest

final class EmbeddedPlayerTests: XCTestCase {
    private var messages: [[String: Any]] = []

    private func player() -> EmbeddedPlayer {
        messages = []
        return EmbeddedPlayer(muted: true, log: { print("[embedded] \($0)") }) { [unowned self] in
            XCTAssertTrue(Thread.isMainThread)
            messages.append($0)
        }
    }

    private func fixture(_ name: String) throws -> String {
        try TestMedia.directory("PA_PLAYER_FIXTURES").appendingPathComponent(name).path
    }

    /// Runs the main queue, where the messages come.
    @discardableResult
    private func wait(_ timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return true
    }

    private var states: [[String: Any]] {
        messages.compactMap { message in
            guard message["type"] as? String == "state", let json = message["state"] as? String else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        }
    }

    private func send(_ player: EmbeddedPlayer, _ method: String, _ args: [String: Any] = [:]) throws {
        XCTAssertTrue(try player.handle(method, args) != nil, "\(method) is unknown")
    }

    func testPlaysFromAPlaceAndTellsAboutIt() throws {
        let film = player()
        defer { film.close() }
        try send(film, "open", ["uri": fixture("chapters.mkv"), "start_ms": 3000, "play": true])
        XCTAssertTrue(wait { messages.contains { $0["type"] as? String == "position" } })

        // What the film is comes before the state that says it is open.
        let opened = try XCTUnwrap(messages.firstIndex { $0["type"] as? String == "opened" })
        let loaded = try XCTUnwrap(messages.firstIndex { ($0["state"] as? String)?.contains("\"loaded\":true") == true })
        XCTAssertLessThan(opened, loaded)
        let chapters = try XCTUnwrap(messages[opened]["chapters"] as? [[String: Any]])
        XCTAssertEqual(chapters.map { $0["title"] as? String }, ["Opening", "Rest"])
        XCTAssertEqual(chapters.map { $0["start_ms"] as? Int64 }, [0, 4000])
        let stats = try XCTUnwrap(messages[opened]["stats"] as? [String: Any])
        XCTAssertEqual(stats["video_width"] as? UInt32, 320)
        XCTAssertNotNil(stats["video_codec"])
        XCTAssertNotNil(stats["audio_codec"])

        let position = messages.compactMap { $0["position_ms"] as? UInt64 }
        XCTAssertGreaterThanOrEqual(position.first ?? 0, 2900)
        let state = try XCTUnwrap(states.last)
        XCTAssertEqual((state["audio_tracks"] as? [Any])?.count, 2)
        XCTAssertEqual((state["duration_ms"] as? NSNumber)?.intValue ?? 0, 12000, accuracy: 100)
        // Everything can go over a Flutter channel as it is.
        for message in messages { XCTAssertTrue(JSONSerialization.isValidJSONObject(message), "\(message)") }
    }

    func testCommands() throws {
        let film = player()
        defer { film.close() }
        try send(film, "open", ["uri": fixture("contract-1.mkv"), "start_ms": 0, "play": false])
        XCTAssertTrue(wait { states.last?["loaded"] as? Bool == true })
        try send(film, "setRate", ["rate": 1.5])
        try send(film, "setVolume", ["volume": 30])
        try send(film, "setAudioTrack", ["track": "a1"])
        try send(film, "addSubtitle", ["uri": fixture("external.srt"), "title": "external.srt", "language": "en", "select": false])
        XCTAssertTrue(wait { (states.last?["subtitle_tracks"] as? [Any])?.count == 2 })
        let tracks = try XCTUnwrap(states.last?["subtitle_tracks"] as? [[String: Any]])
        let external = try XCTUnwrap(tracks.first { $0["external"] as? Bool == true })
        XCTAssertEqual(external["title"] as? String, "external.srt")
        let chosen = states.last?["subtitle_track"]
        XCTAssertTrue(chosen == nil || chosen is NSNull)
        try send(film, "setSubtitleTrack", ["track": external["id"] as Any])
        try send(film, "seek", ["position_ms": 1000])
        XCTAssertTrue(wait { messages.contains { $0["text"] as? String == "External subtitle" } })
        try send(film, "setSubtitleTrack")
        try send(film, "play")
        XCTAssertTrue(wait { states.last?["playing"] as? Bool == true })
        try send(film, "pause")
        XCTAssertTrue(wait { states.last?["playing"] as? Bool == false })
        XCTAssertEqual((states.last?["rate"] as? NSNumber)?.doubleValue, 1.5)
        XCTAssertEqual((states.last?["volume"] as? NSNumber)?.doubleValue, 30)
        XCTAssertNotNil((try film.handle("stats", [:]) ?? nil) as? [String: Any])
        XCTAssertTrue(try film.handle("nonsense", [:]) == nil)
        XCTAssertThrowsError(try film.handle("seek", [:]))
        XCTAssertThrowsError(try film.handle("open", ["uri": ""]))
    }

    /// What the first film still had to say is not taken for the second.
    func testEveryMessageNamesItsFilm() throws {
        let film = player()
        defer { film.close() }
        try send(film, "open", ["film": 1, "uri": fixture("contract-1.mkv"), "start_ms": 5000, "play": true])
        XCTAssertTrue(wait { messages.contains { $0["type"] as? String == "position" } })
        // On its way when the next one is opened.
        try send(film, "pause")
        try send(film, "open", ["film": 2, "uri": fixture("contract-2.mkv"), "start_ms": 0, "play": false])
        XCTAssertTrue(wait { messages.contains { $0["film"] as? Int == 2 && $0["type"] as? String == "position" } })
        let second = messages.filter { $0["film"] as? Int == 2 }
        XCTAssertTrue((second.first?["state"] as? String)?.contains("\"loaded\":false") == true)
        XCTAssertFalse(second.contains { ($0["position_ms"] as? UInt64 ?? 0) >= 5000 })
        // 0: the empty player before the first film.
        XCTAssertEqual(Set(messages.compactMap { $0["film"] as? Int }).subtracting([0]), [1, 2])
    }

    /// The core's rules decide: what is for libmpv never starts here.
    func testAFilmForTheOtherEngineIsRefused() throws {
        let film = player()
        defer { film.close() }
        let uri = try fixture("contract-1.mkv")
        for (uri, facts) in [
            (uri, ["source": "live"]), (uri, ["split": true]), ("edl://a.mkv;b.mkv", [:]),
        ] as [(String, [String: Any])] {
            XCTAssertThrowsError(try film.handle("open", ["uri": uri, "start_ms": 0, "facts": facts])) { error in
                guard case EngineError.Unsupported = error else { return XCTFail("\(error)") }
            }
        }
        try send(film, "open", ["uri": uri, "start_ms": 0, "play": false, "facts": [
            "file_name": "/f/contract-1.mkv", "container": "matroska,webm", "video_codec": "h264",
            "hdr": [String](), "audio_formats": ["aac"], "bit_depth": 8,
        ] as [String: Any]])
        XCTAssertTrue(wait { states.last?["loaded"] as? Bool == true })
    }

    /// The app then plays it with its other engine.
    func testABrokenSourceIsAnErrorInTheState() throws {
        let film = player()
        defer { film.close() }
        try send(film, "open", ["uri": "/nonexistent/film.mkv", "start_ms": 0, "play": true])
        XCTAssertTrue(wait { states.last?["error"] is [String: Any] })
    }

    /// A download that stopped half-way is not a watched film.
    func testAFileThatBreaksOffDoesNotJumpToTheEnd() throws {
        let whole = try Data(contentsOf: URL(fileURLWithPath: fixture("contract-1.mkv")))
        let half = FileManager.default.temporaryDirectory.appendingPathComponent("half-\(UUID().uuidString).mkv")
        try whole.prefix(whole.count / 3).write(to: half)
        defer { try? FileManager.default.removeItem(at: half) }
        let film = player()
        defer { film.close() }
        try send(film, "open", ["uri": half.path, "start_ms": 0, "play": true])
        XCTAssertTrue(wait { states.last?["completed"] as? Bool == true || states.last?["error"] is [String: Any] })
        let last = messages.compactMap { $0["position_ms"] as? UInt64 }.last ?? 0
        XCTAssertLessThan(last, 8000)
    }

    /// BUG-253: whatever is on its way to the interface is dropped.
    func testNothingIsSentAfterClose() throws {
        let film = player()
        try send(film, "open", ["uri": fixture("contract-1.mkv"), "start_ms": 0, "play": true])
        XCTAssertTrue(wait { states.last?["playing"] as? Bool == true && states.last?["loaded"] as? Bool == true })
        // The queue of the main thread is full of events now.
        Thread.sleep(forTimeInterval: 0.6)
        film.close()
        let count = messages.count
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        XCTAssertEqual(messages.count, count)
        film.close()
    }

    func testThePictureLiesWhereTheAppPutsIt() throws {
        let film = player()
        defer { film.close() }
        film.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        film.place(CGRect(x: 100, y: 50, width: 640, height: 360), fit: "cover")
        let picture = try XCTUnwrap(film.view.subviews.first)
        XCTAssertEqual(picture.frame, CGRect(x: 100, y: 50, width: 640, height: 360))
        XCTAssertEqual(film.engine.displayLayer.videoGravity, .resizeAspectFill)
        // A hole of no size (the page is being built) moves nothing.
        film.place(.zero, fit: "contain")
        XCTAssertEqual(picture.frame.width, 640)
        XCTAssertEqual(film.engine.displayLayer.videoGravity, .resizeAspect)
        #if os(macOS)
        XCTAssertNil(film.view.hitTest(NSPoint(x: 200, y: 200)))
        XCTAssertTrue(film.view.isFlipped)
        // The window grows: the film does too, before the app says where.
        film.view.setFrameSize(NSSize(width: 1000, height: 700))
        XCTAssertEqual(picture.frame, CGRect(x: 100, y: 50, width: 840, height: 460))
        #endif
    }
}
#endif
