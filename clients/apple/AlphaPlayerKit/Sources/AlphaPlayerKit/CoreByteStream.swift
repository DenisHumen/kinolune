// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-003: files of sources (SMB, WebDAV, SFTP, ...) read by the Apple
// engines straight from the core, without the loopback HTTP proxy
// (ADR-NNNN, same idea as ADR-0127 for Media3 on Android).

import Foundation
import PACore

/// A file with a fixed size and positional reads from any thread. The core
/// `CoreByteSource` is one; tests use their own.
public protocol PositionalByteSource: AnyObject {
    /// Size in bytes, fixed at open time.
    func size() -> UInt64
    /// Up to `maxLen` bytes from `offset`; empty at or past the end. A short
    /// read is not an error. Blocks the calling thread.
    func readAt(offset: UInt64, maxLen: UInt32) throws -> Data
}

extension CoreByteSource: PositionalByteSource {}

/// How engines find the file behind a media URI.
///
/// The app gives every engine the same URI: for files of sources it is the
/// URL of the loopback proxy `pa-proxy` (ADR-0038). When that proxy runs in
/// the same copy of the core as these bindings, `isLocal` is true and
/// `open` returns the file directly; otherwise the engine reads the URL over
/// HTTP as before.
public struct ByteSourceResolver {
    /// Whether `open` can serve this URI. Cheap: called on the engine queue
    /// before every load.
    public var isLocal: (String) -> Bool
    /// Opens the file behind a URI for which `isLocal` was true. Called on
    /// a player thread; may block (network).
    public var open: (String) throws -> PositionalByteSource
    /// Longest wait for one `open` or one read of the core. A call that
    /// takes longer fails with `CoreByteStream.Failure.timedOut` and the
    /// player gets an error instead of hanging (a stuck SMB server, or a
    /// URI that a copy of the core calls local but cannot serve).
    public var timeout: TimeInterval

    /// Default `timeout`: as long as mpv waits for a network stream.
    public static let defaultTimeout: TimeInterval = 60

    public init(
        isLocal: @escaping (String) -> Bool,
        open: @escaping (String) throws -> PositionalByteSource,
        timeout: TimeInterval = ByteSourceResolver.defaultTimeout
    ) {
        self.isLocal = isLocal
        self.open = open
        self.timeout = timeout
    }

    /// Proxy URLs of this copy of the core (`stream_is_local`, `stream_open`).
    public static let core = ByteSourceResolver(
        isLocal: { streamIsLocal(url: $0) },
        open: { try streamOpen(url: $0) }
    )

    /// Never direct: every URI goes to the engine as it is.
    public static let disabled = ByteSourceResolver(isLocal: { _ in false }, open: { uri in
        throw StreamError.NotLocal
    })
}

/// A sequential reader with a position over a `PositionalByteSource`, as
/// demuxers want it (mpv `stream_cb`, FFmpeg `AVIOContext`).
///
/// Players read in small pieces (FFmpeg asks for 32 KiB, mpv for its
/// stream buffer); every FFI call copies, so the reader fetches blocks of
/// `blockSize` (512 KiB, as `CoreDataSource` on Android) and serves small
/// reads from the last block. `read` and `seek` come from one player thread
/// at a time; `cancel` from any thread.
///
/// With a `timeout`, every call into the core runs on another thread and
/// the player thread waits for it at most that long; `cancel()` wakes a
/// waiting read at once. So neither a stuck read nor a cancel ever blocks
/// the player: it gets an error (`timedOut`, `cancelled`) and the late
/// call of the core finishes in the background, its bytes dropped. After a
/// timeout the stream stays failed, so a stuck source costs one thread.
public final class CoreByteStream: @unchecked Sendable {
    /// Bytes per call into the core.
    public static let defaultBlockSize: UInt32 = 512 * 1024

    public let source: PositionalByteSource
    /// Size of the file in bytes.
    public let size: UInt64
    private let blockSize: UInt32
    private let timeout: TimeInterval?
    /// Next byte `read` returns.
    public private(set) var position: UInt64 = 0
    private var block = Data()
    private var blockStart: UInt64 = 0
    private let cancelLock = NSLock()
    private var cancelledFlag = false
    private var timedOutFlag = false
    /// The read of the core a player thread waits for, if any.
    private var pending: PendingCall<Data>?

    /// `timeout`: longest wait for one read of the core; `nil` calls the
    /// source on the reading thread and waits as long as it takes.
    public init(
        source: PositionalByteSource,
        blockSize: UInt32 = CoreByteStream.defaultBlockSize,
        timeout: TimeInterval? = nil
    ) {
        self.source = source
        size = source.size()
        self.blockSize = max(blockSize, 1)
        self.timeout = timeout
    }

    /// Why a read failed.
    public enum Failure: Error, Equatable {
        /// `cancel()` was called: the player gave up on this stream.
        case cancelled
        /// The core returned no bytes before the end of the file.
        case unexpectedEnd(offset: UInt64)
        /// The core did not answer within the timeout; the stream stays
        /// failed.
        case timedOut(seconds: TimeInterval)
    }

    /// Whether `cancel()` was called.
    public var isCancelled: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelledFlag
    }

    /// Makes every later `read` fail. With a `timeout`, a read waiting for
    /// the core returns `cancelled` at once; without one it finishes first
    /// (the core has no cancellation of a single read). Never blocks.
    public func cancel() {
        cancelLock.lock()
        cancelledFlag = true
        let waiting = pending
        cancelLock.unlock()
        waiting?.interrupt()
    }

    /// Fails early when cancelled or timed out before.
    private func checkUsable() throws {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        if cancelledFlag { throw Failure.cancelled }
        if timedOutFlag, let timeout { throw Failure.timedOut(seconds: timeout) }
    }

    /// One read of the core, bounded by `timeout` and `cancel()`.
    private func readCore(offset: UInt64) throws -> Data {
        guard let timeout else {
            return try source.readAt(offset: offset, maxLen: blockSize)
        }
        let source = source
        let maxLen = blockSize
        let call = PendingCall { try source.readAt(offset: offset, maxLen: maxLen) }
        cancelLock.lock()
        if cancelledFlag {
            cancelLock.unlock()
            throw Failure.cancelled
        }
        pending = call
        cancelLock.unlock()
        call.start()
        let result = call.wait(timeout: timeout)
        cancelLock.lock()
        pending = nil
        let cancelled = cancelledFlag
        if result == nil, !cancelled { timedOutFlag = true }
        cancelLock.unlock()
        if cancelled { throw Failure.cancelled }
        guard let result else { throw Failure.timedOut(seconds: timeout) }
        return try result.get()
    }

    /// Copies up to `count` bytes at the position into `buffer` and moves
    /// the position on. Returns the number of bytes, 0 at the end of the
    /// file. Throws errors of the core (`StreamError`) and `Failure`.
    public func read(into buffer: UnsafeMutableRawPointer, count: Int) throws -> Int {
        try checkUsable()
        guard count > 0, position < size else { return 0 }
        let blockEnd = blockStart + UInt64(block.count)
        if position < blockStart || position >= blockEnd {
            block = Data()
            let data = try readCore(offset: position)
            guard !data.isEmpty else { throw Failure.unexpectedEnd(offset: position) }
            block = data
            blockStart = position
        }
        let offset = Int(position - blockStart)
        let n = min(count, block.count - offset)
        block.withUnsafeBytes { bytes in
            buffer.copyMemory(from: bytes.baseAddress!.advanced(by: offset), byteCount: n)
        }
        position += UInt64(n)
        return n
    }

    /// Moves the position; `false` (position unchanged) past the end of the
    /// file. The end itself is allowed: the next read returns 0.
    @discardableResult
    public func seek(to offset: UInt64) -> Bool {
        guard offset <= size else { return false }
        position = offset
        return true
    }
}

/// A blocking call run on a global queue that a waiter can give up on: on
/// timeout, or when `interrupt()` wakes it. The call itself cannot be
/// stopped; it finishes in the background and its result is dropped.
final class PendingCall<T>: @unchecked Sendable {
    private let body: () throws -> T
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<T, Error>?

    init(_ body: @escaping () throws -> T) {
        self.body = body
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let value = Result { try body() }
            lock.lock()
            result = value
            lock.unlock()
            done.signal()
        }
    }

    /// Wakes `wait` now, with or without a result.
    func interrupt() {
        done.signal()
    }

    /// The result, or `nil` when the call did not finish in `timeout`
    /// seconds or `interrupt()` came first.
    func wait(timeout: TimeInterval) -> Result<T, Error>? {
        _ = done.wait(timeout: .now() + timeout)
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    /// Runs `body` and waits at most `timeout` seconds for it.
    static func run(timeout: TimeInterval, _ body: @escaping () throws -> T) -> Result<T, Error>? {
        let call = PendingCall(body)
        call.start()
        return call.wait(timeout: timeout)
    }
}
