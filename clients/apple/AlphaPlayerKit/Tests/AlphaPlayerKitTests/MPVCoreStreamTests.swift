// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-003: MPVEngine plays proxy URLs through `pa-core://` (mpv
// stream_cb) from a resolver, without HTTP. The resolver stands in for the
// core: it serves the contract fixtures under a fake proxy URL that nothing
// listens on, so any HTTP access would fail the test.

import Foundation
import PACore
import XCTest

@testable import AlphaPlayerKit

/// A local file read with positional reads, counted.
final class FileByteSource: PositionalByteSource, @unchecked Sendable {
    private let handle: FileHandle
    private let length: UInt64
    private let lock = NSLock()
    private(set) var reads = 0

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        length = try handle.seekToEnd()
    }

    deinit {
        try? handle.close()
    }

    func size() -> UInt64 {
        length
    }

    func readAt(offset: UInt64, maxLen: UInt32) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        reads += 1
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: Int(maxLen)) ?? Data()
    }
}

/// Serves `<base>/<name>` from a directory; counts opens and reads.
final class FixtureResolver: @unchecked Sendable {
    static let base = "http://127.0.0.1:9/token"
    let dir: URL
    private let lock = NSLock()
    private(set) var opened: [String] = []
    private(set) var sources: [FileByteSource] = []

    init(dir: URL) {
        self.dir = dir
    }

    var resolver: ByteSourceResolver {
        ByteSourceResolver(
            isLocal: { $0.hasPrefix(Self.base + "/") },
            open: { [self] uri in
                let name = String(uri.dropFirst(Self.base.count + 1))
                lock.lock()
                opened.append(name)
                lock.unlock()
                let url = dir.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw StreamError.NotFound(details: "no \(name) on the share")
                }
                let source = try FileByteSource(url: url)
                lock.lock()
                sources.append(source)
                lock.unlock()
                return source
            }
        )
    }

    var totalReads: Int {
        lock.lock()
        defer { lock.unlock() }
        return sources.map(\.reads).reduce(0, +)
    }

    /// The contract fixture with every media item behind the fake proxy.
    func contractFixture() throws -> ContractFixture {
        let local = try TestMedia.contractFixture()
        let item = { (name: String) in MediaSource(uri: "\(Self.base)/\(name)", title: name) }
        return ContractFixture(
            items: [item("contract-1.mkv"), item("contract-2.mkv")],
            durationsMs: local.durationsMs,
            broken: MediaSource(uri: "\(Self.base)/missing.mkv", title: nil),
            externalSubtitle: local.externalSubtitle
        )
    }
}

final class MPVCoreStreamTests: XCTestCase {
    private func run(_ name: String) throws {
        let files = FixtureResolver(dir: try TestMedia.directory("PA_PLAYER_FIXTURES"))
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = files.resolver
        let harness = try MPVHarness(fixture: try files.contractFixture(), configuration: configuration)
        defer { try? harness.mpv.closeEngine() }
        if let failure = playerEngineContractRun(name: name, harness: harness) {
            XCTFail("\(name) through pa-core://: \(failure)")
        }
        for problem in harness.problems {
            XCTFail("\(name): \(problem)")
        }
        XCTAssertFalse(files.opened.isEmpty, "\(name): the resolver was used")
    }

    /// SUB-053: the parts of a playlist are relative addresses: mpv reads it
    /// and them from the HTTP proxy.
    func testAPlaylistStaysWithTheHTTPProxy() {
        let files = MPVCoreStreamProtocol(
            resolver: ByteSourceResolver(isLocal: { _ in true }, open: { _ in throw StreamError.NotLocal })
        )
        let film = FixtureResolver.base + "/1/film.mkv"
        XCTAssertEqual(files.mpvURI(for: film), "pa-core://" + film)
        XCTAssertEqual(files.mpvURI(for: film + "?list=a.m3u8"), "pa-core://" + film + "?list=a.m3u8")
        XCTAssertNil(files.mpvURI(for: FixtureResolver.base + "/1/film.mkv/index.m3u8"))
        XCTAssertNil(files.mpvURI(for: FixtureResolver.base + "/1/film.mkv/index.m3u8?n=1"))
    }

    // The contract cases that load, seek and switch files: every one of
    // them reads only through the resolver.
    func testOpenLoadsItem() throws { try run("open_loads_item") }
    func testOpenAtStartPosition() throws { try run("open_at_start_position") }
    func testOpenBrokenSource() throws { try run("open_broken_source") }
    func testSeekClamps() throws { try run("seek_clamps") }
    func testSelectTracks() throws { try run("select_tracks") }
    func testPlaylistAdvanceAndJump() throws { try run("playlist_advance_and_jump") }

    func testPlaysAndSeeksThroughTheCoreStream() throws {
        let files = FixtureResolver(dir: try TestMedia.directory("PA_PLAYER_FIXTURES"))
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = files.resolver
        let engine = try MPVEngine(configuration: configuration)
        defer { try? engine.closeEngine() }
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: "\(FixtureResolver.base)/contract-1.mkv", title: nil)],
            index: 0, startPositionMs: 0, play: false
        ))
        waitUntil(timeout: 60, poll: 0.1) {
            engine.settle(timeout: 1)
            return engine.state().loaded || engine.state().error != nil
        }
        XCTAssertNil(engine.state().error)
        XCTAssertTrue(engine.state().loaded)
        XCTAssertEqual(Double(engine.state().durationMs), 12_000, accuracy: 100)
        XCTAssertEqual(files.opened.first, "contract-1.mkv")
        XCTAssertGreaterThan(files.totalReads, 0)

        try engine.seek(positionMs: 9_000)
        engine.settle(timeout: 30)
        XCTAssertEqual(Double(engine.state().positionMs), 9_000, accuracy: 500)
        XCTAssertNil(engine.state().error)
    }

    /// LIB-020: a split movie is one `edl://` timeline whose parts are
    /// read through the resolver too, not by mpv's HTTP client.
    func testSplitMoviePartsAreReadThroughTheCoreStream() throws {
        let files = FixtureResolver(dir: try TestMedia.directory("PA_PLAYER_FIXTURES"))
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = files.resolver
        let engine = try MPVEngine(configuration: configuration)
        defer { try? engine.closeEngine() }
        let uri = MPVEDL.uri(parts: ["\(FixtureResolver.base)/contract-1.mkv", "\(FixtureResolver.base)/contract-2.mkv"])
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: uri, title: nil)], index: 0, startPositionMs: 0, play: false
        ))
        waitUntil(timeout: 60, poll: 0.1) {
            engine.settle(timeout: 1)
            return engine.state().loaded || engine.state().error != nil
        }
        XCTAssertNil(engine.state().error)
        XCTAssertTrue(engine.state().loaded)
        XCTAssertEqual(Set(files.opened), ["contract-1.mkv", "contract-2.mkv"])
        XCTAssertGreaterThan(engine.state().durationMs, 12_000, "both parts on one timeline")
    }

    func testEDLURIsRoundTrip() {
        let parts = ["http://127.0.0.1:9/t/a;b,c.mkv", "file:///Фильм CD2.avi"]
        let uri = MPVEDL.uri(parts: parts)
        XCTAssertEqual(MPVEDL.parts(of: uri), parts)
        XCTAssertEqual(MPVEDL.uri(parts: ["file:///one.mkv"]), "file:///one.mkv")
        XCTAssertNil(MPVEDL.parts(of: "edl://a.mkv,0,10;b.mkv"), "other EDL forms are left to mpv")
        XCTAssertEqual(MPVEDL.mapParts(of: uri) { "pa-core://" + $0 }, MPVEDL.uri(parts: parts.map { "pa-core://" + $0 }))
    }

    /// BUG-109: only an `edl://` over `pa-core://` parts is loaded with
    /// `load-unsafe-playlists`, and only for that file.
    func testUnsafePlaylistsOnlyForCoreStreamSplitMovies() {
        XCTAssertEqual(MPVEngine.loadCommand("/m/a.mkv"), ["loadfile", "/m/a.mkv", "replace"])
        let http = MPVEDL.uri(parts: ["http://h/a.mkv", "http://h/b.mkv"])
        XCTAssertEqual(MPVEngine.loadCommand(http), ["loadfile", http, "replace"])
        let core = MPVEDL.uri(parts: ["pa-core://http://h/a.mkv", "pa-core://http://h/b.mkv"])
        XCTAssertEqual(MPVEngine.loadCommand(core), ["loadfile", core, "replace", "-1", "load-unsafe-playlists=yes"])
    }

    /// The reason of the core reaches the error of the engine.
    func testMissingFileReportsTheCoreError() throws {
        let files = FixtureResolver(dir: try TestMedia.directory("PA_PLAYER_FIXTURES"))
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = files.resolver
        let engine = try MPVEngine(configuration: configuration)
        defer { try? engine.closeEngine() }
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: "\(FixtureResolver.base)/missing.mkv", title: nil)],
            index: 0, startPositionMs: 0, play: true
        ))
        waitUntil(timeout: 60, poll: 0.1) {
            engine.settle(timeout: 1)
            return engine.state().error != nil
        }
        guard case let .Source(details)? = engine.state().error else {
            return XCTFail("expected a source error, got \(String(describing: engine.state().error))")
        }
        XCTAssertTrue(details.contains("no missing.mkv on the share"), details)
    }

    /// Without a resolver the same URI goes to mpv as HTTP, and fails
    /// because nothing listens there: proof that the tests above did not
    /// use HTTP.
    func testDisabledResolverLeavesTheURIToMPV() throws {
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = .disabled
        let engine = try MPVEngine(configuration: configuration)
        defer { try? engine.closeEngine() }
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: "\(FixtureResolver.base)/contract-1.mkv", title: nil)],
            index: 0, startPositionMs: 0, play: true
        ))
        waitUntil(timeout: 60, poll: 0.1) {
            engine.settle(timeout: 1)
            return engine.state().error != nil || engine.state().loaded
        }
        XCTAssertFalse(engine.state().loaded)
        XCTAssertNotNil(engine.state().error)
    }

    // MARK: Wrong copy of the core, stuck core

    /// Opens the engine on `uri` and waits for an error or a load; returns
    /// how long that took.
    private func openAndWait(_ engine: MPVEngine, _ uri: String) throws -> TimeInterval {
        let started = Date()
        try engine.openMedia(request: OpenRequest(
            items: [MediaSource(uri: uri, title: nil)],
            index: 0, startPositionMs: 0, play: true
        ))
        waitUntil(timeout: 60, poll: 0.1) {
            engine.settle(timeout: 1)
            return engine.state().error != nil || engine.state().loaded
        }
        return Date().timeIntervalSince(started)
    }

    /// The Flutter case: the proxy runs in another copy of the core (FRB),
    /// so the real resolver of this copy must not call its URL local, and
    /// mpv reads it over HTTP (here nothing listens: a quick error, no
    /// hang in `pa-core://`).
    func testCoreResolverLeavesAProxyOfAnotherCopyToMPV() throws {
        let foreign = "http://127.0.0.1:9/0123456789abcdef/Films/movie.mkv"
        XCTAssertFalse(ByteSourceResolver.core.isLocal(foreign))
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = .core
        let engine = try MPVEngine(configuration: configuration)
        defer { try? engine.closeEngine() }
        let took = try openAndWait(engine, foreign)
        XCTAssertFalse(engine.state().loaded)
        XCTAssertNotNil(engine.state().error)
        XCTAssertLessThan(took, 30, "the load must fail fast, not hang")
    }

    /// A copy of the core that calls the URI local but does not own the
    /// stream (`stream_open` -> NotLocal): the load fails with that error.
    func testLocalURIThatThisCopyCannotOpenFails() throws {
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = ByteSourceResolver(isLocal: { _ in true }, open: { _ in throw StreamError.NotLocal })
        let engine = try MPVEngine(configuration: configuration)
        defer { try? engine.closeEngine() }
        let took = try openAndWait(engine, "\(FixtureResolver.base)/contract-1.mkv")
        XCTAssertFalse(engine.state().loaded)
        guard case let .Source(details)? = engine.state().error else {
            return XCTFail("expected a source error, got \(String(describing: engine.state().error))")
        }
        XCTAssertTrue(details.contains("NotLocal"), details)
        XCTAssertLessThan(took, 30)
    }

    /// `open` of the core never returns: the load fails after the timeout
    /// and closing the engine does not wait for the stuck call.
    func testStuckOpenTimesOut() throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = ByteSourceResolver(isLocal: { _ in true }, open: { _ in
            gate.wait()
            throw StreamError.NotLocal
        }, timeout: 1)
        let engine = try MPVEngine(configuration: configuration)
        let took = try openAndWait(engine, "\(FixtureResolver.base)/contract-1.mkv")
        XCTAssertFalse(engine.state().loaded)
        guard case let .Source(details)? = engine.state().error else {
            return XCTFail("expected a source error, got \(String(describing: engine.state().error))")
        }
        XCTAssertTrue(details.contains("timedOut"), details)
        XCTAssertLessThan(took, 30)
        let closing = Date()
        try engine.closeEngine()
        XCTAssertLessThan(Date().timeIntervalSince(closing), 10)
    }

    /// Reads of the core stop answering after the header: the engine gets
    /// an error within the timeout instead of hanging, and closes quickly.
    func testStuckReadsTimeOutAndCloseDoesNotHang() throws {
        let fixtures = try TestMedia.directory("PA_PLAYER_FIXTURES")
        let gate = DispatchSemaphore(value: 0)
        defer { for _ in 0 ..< 64 { gate.signal() } }
        let file = try FileByteSource(url: fixtures.appendingPathComponent("contract-1.mkv"))
        let stuck = StuckByteSource(file, gate: gate, answering: 0)
        var configuration = MPVEngineConfiguration.headless
        configuration.byteSources = ByteSourceResolver(isLocal: { _ in true }, open: { _ in stuck }, timeout: 1)
        let engine = try MPVEngine(configuration: configuration)
        let took = try openAndWait(engine, "\(FixtureResolver.base)/contract-1.mkv")
        XCTAssertFalse(engine.state().loaded)
        XCTAssertNotNil(engine.state().error)
        XCTAssertLessThan(took, 30)
        let closing = Date()
        try engine.closeEngine()
        XCTAssertLessThan(Date().timeIntervalSince(closing), 10)
    }
}

/// Answers the first `answering` reads from `inner`, then blocks every read
/// until `gate` is signalled (a stuck SMB server).
final class StuckByteSource: PositionalByteSource, @unchecked Sendable {
    private let inner: PositionalByteSource
    private let gate: DispatchSemaphore
    private let lock = NSLock()
    private var left: Int

    init(_ inner: PositionalByteSource, gate: DispatchSemaphore, answering: Int) {
        self.inner = inner
        self.gate = gate
        left = answering
    }

    func size() -> UInt64 {
        inner.size()
    }

    func readAt(offset: UInt64, maxLen: UInt32) throws -> Data {
        lock.lock()
        let answer = left > 0
        if answer { left -= 1 }
        lock.unlock()
        if !answer {
            gate.wait()
            throw StreamError.Unavailable(details: "stuck")
        }
        return try inner.readAt(offset: offset, maxLen: maxLen)
    }
}
