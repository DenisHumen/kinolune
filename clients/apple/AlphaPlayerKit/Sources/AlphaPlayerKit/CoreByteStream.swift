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

    public init(isLocal: @escaping (String) -> Bool, open: @escaping (String) throws -> PositionalByteSource) {
        self.isLocal = isLocal
        self.open = open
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
public final class CoreByteStream: @unchecked Sendable {
    /// Bytes per call into the core.
    public static let defaultBlockSize: UInt32 = 512 * 1024

    public let source: PositionalByteSource
    /// Size of the file in bytes.
    public let size: UInt64
    private let blockSize: UInt32
    /// Next byte `read` returns.
    public private(set) var position: UInt64 = 0
    private var block = Data()
    private var blockStart: UInt64 = 0
    private let cancelLock = NSLock()
    private var cancelledFlag = false

    public init(source: PositionalByteSource, blockSize: UInt32 = CoreByteStream.defaultBlockSize) {
        self.source = source
        size = source.size()
        self.blockSize = max(blockSize, 1)
    }

    /// Why a read failed.
    public enum Failure: Error, Equatable {
        /// `cancel()` was called: the player gave up on this stream.
        case cancelled
        /// The core returned no bytes before the end of the file.
        case unexpectedEnd(offset: UInt64)
    }

    /// Whether `cancel()` was called.
    public var isCancelled: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelledFlag
    }

    /// Makes every later `read` fail; a read already waiting for the core
    /// finishes first (the core has no cancellation of a single read).
    public func cancel() {
        cancelLock.lock()
        cancelledFlag = true
        cancelLock.unlock()
    }

    /// Copies up to `count` bytes at the position into `buffer` and moves
    /// the position on. Returns the number of bytes, 0 at the end of the
    /// file. Throws errors of the core (`StreamError`) and `Failure`.
    public func read(into buffer: UnsafeMutableRawPointer, count: Int) throws -> Int {
        if isCancelled { throw Failure.cancelled }
        guard count > 0, position < size else { return 0 }
        let blockEnd = blockStart + UInt64(block.count)
        if position < blockStart || position >= blockEnd {
            block = Data()
            let data = try source.readAt(offset: position, maxLen: blockSize)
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
