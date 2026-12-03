// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-003: MPVEngine plays proxy URLs through `pa-core://` (mpv
// stream_cb) from a resolver, without HTTP. The resolver stands in for the
// core: it serves the contract fixtures under a fake proxy URL that nothing
// listens on, so any HTTP access would fail the test.

import AlphaPlayerKit
import Foundation
import PACore
import XCTest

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
}
