// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-003: the reader over files of the core and the FFmpeg AVIO
// callbacks of our own engine. No mpv and no FFmpeg needed.

import AlphaPlayerKit
import Foundation
import PACore
import XCTest

/// Bytes in memory with a log of the calls into the "core".
final class MemoryByteSource: PositionalByteSource, @unchecked Sendable {
    let bytes: Data
    private let lock = NSLock()
    private var calls: [(offset: UInt64, maxLen: UInt32)] = []
    /// Reads from this offset on fail, like a dropped SMB connection.
    var failFrom: UInt64?
    /// Returns nothing from this offset on, as a truncated file would.
    var truncateAt: UInt64?

    init(count: Int) {
        bytes = Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 256) })
    }

    var readCalls: [(offset: UInt64, maxLen: UInt32)] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func size() -> UInt64 {
        UInt64(bytes.count)
    }

    func readAt(offset: UInt64, maxLen: UInt32) throws -> Data {
        lock.lock()
        calls.append((offset, maxLen))
        lock.unlock()
        if let failFrom, offset >= failFrom {
            throw StreamError.Unavailable(details: "connection reset")
        }
        let end = min(UInt64(bytes.count), truncateAt ?? .max, offset + UInt64(maxLen))
        guard offset < end else { return Data() }
        return bytes.subdata(in: Int(offset) ..< Int(end))
    }
}

final class CoreByteStreamTests: XCTestCase {
    private func read(_ stream: CoreByteStream, _ count: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        let n = try buffer.withUnsafeMutableBytes { try stream.read(into: $0.baseAddress!, count: count) }
        return Data(buffer[0 ..< n])
    }

    func testSmallReadsAreServedFromOneBlock() throws {
        let source = MemoryByteSource(count: 10_000)
        let stream = CoreByteStream(source: source, blockSize: 4096)
        XCTAssertEqual(stream.size, 10_000)
        var all = Data()
        while true {
            let chunk = try read(stream, 1000)
            if chunk.isEmpty { break }
            all.append(chunk)
        }
        XCTAssertEqual(all, source.bytes)
        XCTAssertEqual(stream.position, 10_000)
        // 10 000 bytes in blocks of 4096: three calls, never re-reading.
        XCTAssertEqual(source.readCalls.map(\.offset), [0, 4096, 8192])
        XCTAssertTrue(source.readCalls.allSatisfy { $0.maxLen == 4096 })
        // At the end: 0, without asking the core again.
        XCTAssertEqual(try read(stream, 10).count, 0)
        XCTAssertEqual(source.readCalls.count, 3)
    }

    func testReadsStopAtTheBlockEdge() throws {
        let source = MemoryByteSource(count: 10_000)
        let stream = CoreByteStream(source: source, blockSize: 4096)
        XCTAssertEqual(try read(stream, 4000), source.bytes.subdata(in: 0 ..< 4000))
        // A short read up to the end of the block, then the next block.
        XCTAssertEqual(try read(stream, 500), source.bytes.subdata(in: 4000 ..< 4096))
        XCTAssertEqual(try read(stream, 500), source.bytes.subdata(in: 4096 ..< 4596))
        // Outside the block a new one starts where the read starts.
        stream.seek(to: 9000)
        XCTAssertEqual(try read(stream, 500), source.bytes.subdata(in: 9000 ..< 9500))
        XCTAssertEqual(source.readCalls.map(\.offset), [0, 4096, 9000])
    }

    func testSeekWithinAndOutsideTheBlock() throws {
        let source = MemoryByteSource(count: 10_000)
        let stream = CoreByteStream(source: source, blockSize: 4096)
        _ = try read(stream, 10)
        XCTAssertTrue(stream.seek(to: 2000))
        XCTAssertEqual(try read(stream, 10), source.bytes.subdata(in: 2000 ..< 2010))
        XCTAssertEqual(source.readCalls.count, 1, "inside the block: no new call")
        XCTAssertTrue(stream.seek(to: 9000))
        XCTAssertEqual(try read(stream, 10), source.bytes.subdata(in: 9000 ..< 9010))
        XCTAssertEqual(source.readCalls.last?.offset, 9000)
        // The end is a valid position; past it is not.
        XCTAssertTrue(stream.seek(to: 10_000))
        XCTAssertEqual(try read(stream, 10).count, 0)
        XCTAssertFalse(stream.seek(to: 10_001))
        XCTAssertEqual(stream.position, 10_000)
    }

    func testErrorsOfTheCoreReachTheReader() throws {
        let source = MemoryByteSource(count: 10_000)
        source.failFrom = 4096
        let stream = CoreByteStream(source: source, blockSize: 4096)
        XCTAssertEqual(try read(stream, 4096).count, 4096)
        XCTAssertThrowsError(try read(stream, 10)) { error in
            guard case StreamError.Unavailable = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(stream.position, 4096, "a failed read does not move")
    }

    func testEmptyReadBeforeTheEndIsAnError() {
        let source = MemoryByteSource(count: 10_000)
        source.truncateAt = 5000
        let stream = CoreByteStream(source: source, blockSize: 4096)
        stream.seek(to: 6000)
        XCTAssertThrowsError(try read(stream, 10)) { error in
            XCTAssertEqual(error as? CoreByteStream.Failure, .unexpectedEnd(offset: 6000))
        }
    }

    func testCancelFailsLaterReads() throws {
        let stream = CoreByteStream(source: MemoryByteSource(count: 100))
        XCTAssertEqual(try read(stream, 10).count, 10)
        stream.cancel()
        XCTAssertTrue(stream.isCancelled)
        XCTAssertThrowsError(try read(stream, 10)) { error in
            XCTAssertEqual(error as? CoreByteStream.Failure, .cancelled)
        }
    }

    func testDisabledResolverServesNothing() {
        XCTAssertFalse(ByteSourceResolver.disabled.isLocal("http://127.0.0.1:1/t/a.mkv"))
        XCTAssertThrowsError(try ByteSourceResolver.disabled.open("http://127.0.0.1:1/t/a.mkv"))
    }

    /// The real core: a URL that no proxy of this library serves is not
    /// local (the engines then read it over HTTP).
    func testCoreResolverSendsForeignURLsToHTTP() {
        XCTAssertFalse(ByteSourceResolver.core.isLocal("http://127.0.0.1:1/0000/a.mkv"))
        XCTAssertFalse(ByteSourceResolver.core.isLocal("file:///tmp/a.mkv"))
        XCTAssertThrowsError(try ByteSourceResolver.core.open("http://127.0.0.1:1/0000/a.mkv")) { error in
            guard case StreamError.NotLocal = error else { return XCTFail("\(error)") }
        }
    }
}

final class CoreAVIOTests: XCTestCase {
    private func withAVIO(_ source: MemoryByteSource, _ body: (UnsafeMutableRawPointer, CoreByteStream) throws -> Void) rethrows {
        let stream = CoreByteStream(source: source, blockSize: 4096)
        let opaque = CoreAVIO.retain(stream)
        defer { CoreAVIO.release(opaque) }
        try body(opaque, stream)
    }

    private func readPacket(_ opaque: UnsafeMutableRawPointer, _ size: Int32) -> (Int32, Data) {
        var buffer = [UInt8](repeating: 0, count: Int(max(size, 0)))
        let n = buffer.withUnsafeMutableBufferPointer { CoreAVIO.readPacket(opaque, $0.baseAddress, size) }
        return (n, n > 0 ? Data(buffer[0 ..< Int(n)]) : Data())
    }

    func testReadsUntilEOF() {
        let source = MemoryByteSource(count: 5000)
        withAVIO(source) { opaque, _ in
            var all = Data()
            var result: Int32 = 0
            repeat {
                let (n, data) = readPacket(opaque, Int32(CoreAVIO.bufferSize))
                result = n
                all.append(data)
            } while result > 0
            XCTAssertEqual(result, CoreAVIO.errorEOF)
            XCTAssertEqual(all, source.bytes)
        }
    }

    func testSeekModes() {
        let source = MemoryByteSource(count: 5000)
        withAVIO(source) { opaque, stream in
            XCTAssertEqual(CoreAVIO.seek(opaque, 0, CoreAVIO.seekSize), 5000)
            XCTAssertEqual(CoreAVIO.seek(opaque, 0, CoreAVIO.seekSize | CoreAVIO.seekForce), 5000)
            XCTAssertEqual(stream.position, 0, "AVSEEK_SIZE does not move")
            XCTAssertEqual(CoreAVIO.seek(opaque, 1000, SEEK_SET), 1000)
            XCTAssertEqual(CoreAVIO.seek(opaque, 500, SEEK_CUR | CoreAVIO.seekForce), 1500)
            XCTAssertEqual(CoreAVIO.seek(opaque, -100, SEEK_END), 4900)
            XCTAssertEqual(readPacket(opaque, 10).1, source.bytes.subdata(in: 4900 ..< 4910))
            // Before the start, past the end, unknown whence: EINVAL, no move.
            XCTAssertEqual(CoreAVIO.seek(opaque, -1, SEEK_SET), Int64(CoreAVIO.errorInvalid))
            XCTAssertEqual(CoreAVIO.seek(opaque, 1, SEEK_END), Int64(CoreAVIO.errorInvalid))
            XCTAssertEqual(CoreAVIO.seek(opaque, .max, SEEK_CUR), Int64(CoreAVIO.errorInvalid))
            XCTAssertEqual(CoreAVIO.seek(opaque, 0, 7), Int64(CoreAVIO.errorInvalid))
            XCTAssertEqual(stream.position, 4910)
        }
    }

    func testErrorsAndCancel() {
        let source = MemoryByteSource(count: 10_000)
        source.failFrom = 4096
        withAVIO(source) { opaque, stream in
            XCTAssertEqual(readPacket(opaque, 4096).0, 4096)
            XCTAssertEqual(readPacket(opaque, 10).0, CoreAVIO.errorIO)
            XCTAssertEqual(CoreAVIO.seek(opaque, 0, SEEK_SET), 0)
            stream.cancel()
            XCTAssertEqual(readPacket(opaque, 10).0, CoreAVIO.errorExit)
            XCTAssertEqual(readPacket(opaque, 0).0, CoreAVIO.errorInvalid)
        }
    }

    func testFFmpegConstants() {
        // FFERRTAG(a, b, c, d) = -(a | b << 8 | c << 16 | d << 24)
        func tag(_ s: String) -> Int32 {
            let b = Array(s.utf8).map(Int32.init)
            return -(b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24)
        }
        XCTAssertEqual(CoreAVIO.errorEOF, tag("EOF "))
        XCTAssertEqual(CoreAVIO.errorExit, tag("EXIT"))
    }
}

/// Timeouts and cancel never block the player thread.
final class CoreByteStreamTimeoutTests: XCTestCase {
    private func read(_ stream: CoreByteStream, _ count: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        let n = try buffer.withUnsafeMutableBytes { try stream.read(into: $0.baseAddress!, count: count) }
        return Data(buffer[0 ..< n])
    }

    func testStuckReadTimesOutAndTheStreamStaysFailed() throws {
        let gate = DispatchSemaphore(value: 0)
        defer { for _ in 0 ..< 4 { gate.signal() } }
        let source = StuckByteSource(MemoryByteSource(count: 10_000), gate: gate, answering: 0)
        let stream = CoreByteStream(source: source, blockSize: 4096, timeout: 0.3)
        let started = Date()
        XCTAssertThrowsError(try read(stream, 100)) { error in
            XCTAssertEqual(error as? CoreByteStream.Failure, .timedOut(seconds: 0.3))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        // No second stuck call: the stream fails at once from now on.
        let again = Date()
        XCTAssertThrowsError(try read(stream, 100))
        XCTAssertLessThan(Date().timeIntervalSince(again), 0.2)
    }

    func testCancelWakesAWaitingReadAtOnce() throws {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let source = StuckByteSource(MemoryByteSource(count: 10_000), gate: gate, answering: 0)
        let stream = CoreByteStream(source: source, blockSize: 4096, timeout: 60)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { stream.cancel() }
        let started = Date()
        XCTAssertThrowsError(try read(stream, 100)) { error in
            XCTAssertEqual(error as? CoreByteStream.Failure, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertTrue(stream.isCancelled)
    }

    func testReadsWithATimeoutReturnTheBytes() throws {
        let source = MemoryByteSource(count: 10_000)
        let stream = CoreByteStream(source: source, blockSize: 4096, timeout: 30)
        XCTAssertEqual(try read(stream, 5000), source.bytes.subdata(in: 0 ..< 4096))
        XCTAssertEqual(try read(stream, 5000), source.bytes.subdata(in: 4096 ..< 8192))
    }
}
