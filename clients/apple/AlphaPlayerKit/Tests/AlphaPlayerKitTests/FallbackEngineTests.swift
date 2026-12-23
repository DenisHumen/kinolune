// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: our own engine first, libmpv for what it cannot open.

@testable import AlphaPlayerKit
import PACore
import XCTest

final class FallbackEngineTests: XCTestCase {
    private let first = FakeEngine()
    private let second = FakeEngine()
    private let hub = EngineEventHub()
    private var made = 0
    private var events: [EngineEvent] = []

    private func engine(failing: Bool = false) -> FallbackEngine {
        let engine = FallbackEngine(first: first) { [self] in
            made += 1
            if failing { throw EngineError.Internal(details: "no second engine") }
            return second
        }
        hub.add { [self] event, _ in events.append(event) }
        engine.setListener(listener: hub)
        return engine
    }

    private func request(index: UInt32 = 0, startMs: UInt64 = 0, play: Bool = true) -> OpenRequest {
        OpenRequest(items: ["a", "b"].map { MediaSource(uri: "file:///\($0).mkv", title: nil) },
                    index: index, startPositionMs: startMs, play: play)
    }

    private let refused = EngineEvent.error(error: .Decoder(details: "no codec"))

    private func waitUntil(_ condition: @escaping () -> Bool, line: UInt = #line) {
        let done = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 5), .completed, line: line)
    }

    func testAFileThatOpensStaysInTheFirstEngine() throws {
        let engine = engine()
        try engine.openMedia(request: request())
        first.send(.loading(index: 0), .loaded(durationMs: 1000, videoWidth: 640, videoHeight: 360))
        // An error in the middle of the film is not a file it cannot open.
        first.send(refused)
        XCTAssertEqual(events.last, refused)
        XCTAssertEqual(made, 0)
        XCTAssertTrue(engine.current === first)
    }

    func testTheSecondEngineGoesOnWithWhatTheUserAskedFor() throws {
        let engine = engine()
        try engine.openMedia(request: request(startMs: 5000))
        first.send(.loading(index: 0))
        try engine.pause()
        try engine.seek(positionMs: 9000)
        try engine.setRate(rate: 1.5)
        try engine.setVolume(volume: 40)
        try engine.setRepeat(repeat: .one)
        try engine.addExternalSubtitle(uri: "file:///a.srt", title: "A")
        first.send(refused)
        waitUntil { self.second.calls.count == 5 }

        XCTAssertEqual(second.opened, request(startMs: 9000, play: false))
        XCTAssertEqual(second.calls, ["open", "rate 1.5", "volume 40.0", "repeat one", "subtitle file:///a.srt"])
        XCTAssertEqual(first.calls.last, "close")
        XCTAssertFalse(events.contains(refused), "the listener sees one file opening")

        // Everything after that belongs to the second engine only.
        first.send(.closed)
        second.send(.loading(index: 0), .loaded(durationMs: 2000, videoWidth: nil, videoHeight: nil))
        XCTAssertFalse(events.contains(.closed))
        XCTAssertEqual(hub.state.durationMs, 2000)
        try engine.play()
        XCTAssertEqual(second.calls.last, "play")
        second.send(refused)
        XCTAssertEqual(events.last, refused, "there is no third engine")
        XCTAssertEqual(made, 1)
    }

    func testALaterItemStartsFromItsBeginning() throws {
        let engine = engine()
        try engine.openMedia(request: request(startMs: 5000))
        first.send(.loading(index: 0), .loaded(durationMs: 1000, videoWidth: nil, videoHeight: nil))
        try engine.addExternalSubtitle(uri: "file:///a.srt", title: nil)
        first.send(.loading(index: 1), refused)
        waitUntil { self.second.opened != nil }
        XCTAssertEqual(second.opened, request(index: 1))
        XCTAssertFalse(second.calls.contains { $0.hasPrefix("subtitle") })
        try engine.closeEngine()
    }

    func testWithoutASecondEngineTheFirstErrorIsTold() throws {
        let engine = engine(failing: true)
        try engine.openMedia(request: request())
        first.send(refused)
        waitUntil { self.events.contains(self.refused) }
        XCTAssertTrue(engine.current === first)
    }

    func testAClosedPlayerOpensNothing() throws {
        let engine = engine()
        try engine.openMedia(request: request())
        try engine.closeEngine()
        first.send(refused)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(made, 0)
        XCTAssertNil(second.opened)
    }
}

/// Writes down what it is asked for and says what the test tells it to.
private final class FakeEngine: PlayerEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var request: OpenRequest?
    private var listener: EngineListener?

    var calls: [String] { lock.withLock { log } }
    var opened: OpenRequest? { lock.withLock { request } }

    func send(_ events: EngineEvent...) {
        let listener = lock.withLock { self.listener }
        events.forEach { listener?.onEvent(event: $0) }
    }

    private func note(_ call: String) { lock.withLock { log.append(call) } }

    func kind() -> EngineKind { .mpv }
    func setListener(listener: EngineListener?) { lock.withLock { self.listener = listener } }
    func state() -> EngineState { engineStateDefault() }
    func openMedia(request: OpenRequest) throws {
        lock.withLock { self.request = request }
        note("open")
    }
    func play() throws { note("play") }
    func pause() throws { note("pause") }
    func seek(positionMs: UInt64) throws { note("seek \(positionMs)") }
    func setRate(rate: Double) throws { note("rate \(rate)") }
    func setVolume(volume: Double) throws { note("volume \(volume)") }
    func setRepeat(repeat mode: RepeatMode) throws { note("repeat \(mode)") }
    func jump(index: UInt32) throws { note("jump \(index)") }
    func setAudioTrack(id: String?) throws { note("audio") }
    func setSubtitleTrack(id: String?) throws { note("subtitles") }
    func addExternalSubtitle(uri: String, title _: String?) throws { note("subtitle \(uri)") }
    func stats() throws -> PlaybackStats { throw EngineError.InvalidState(details: "fake") }
    func closeEngine() throws { note("close") }
}

final class TextSubtitleLayerTests: XCTestCase {
    func testAPlateAtTheBottomThatFitsItsText() {
        let layer = TextSubtitleLayer()
        XCTAssertTrue(layer.isHidden)
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 900)
        layer.layOut(in: screen, scale: 2, bottomUp: false)
        layer.show("One line")
        XCTAssertFalse(layer.isHidden)
        let one = layer.frame
        XCTAssertEqual(one.midX, screen.midX, accuracy: 1)
        XCTAssertEqual(one.maxY, 837, accuracy: 1)

        layer.show("One line\nand another")
        XCTAssertGreaterThan(layer.frame.height, one.height * 1.5)
        XCTAssertEqual(layer.frame.maxY, one.maxY, accuracy: 1)

        layer.show(String(repeating: "a long subtitle ", count: 40))
        XCTAssertLessThanOrEqual(layer.frame.width, screen.width * 0.85)

        // The Mac counts from the bottom.
        layer.layOut(in: screen, scale: 2, bottomUp: true)
        XCTAssertEqual(layer.frame.minY, 63, accuracy: 1)
        layer.show(" \n")
        XCTAssertTrue(layer.isHidden)
    }
}
