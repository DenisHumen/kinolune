// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-003: FFmpeg custom I/O (AVIOContext) over a file of the core,
// for our own engine FFmpeg -> VideoToolbox (PLAY-APL-005).

import Foundation

/// `read_packet` and `seek` callbacks of `avio_alloc_context` over a
/// `CoreByteStream`. The package does not import FFmpeg headers, so the
/// callbacks use the plain C types of `libavformat/avio.h`; the constants
/// are FFmpeg's.
///
/// ```swift
/// let opaque = CoreAVIO.retain(CoreByteStream(source: try streamOpen(url: uri)))
/// let buffer = av_malloc(CoreAVIO.bufferSize)
/// let avio = avio_alloc_context(buffer, Int32(CoreAVIO.bufferSize), 0, opaque,
///                               CoreAVIO.readPacket, nil, CoreAVIO.seek)
/// format.pointee.pb = avio
/// format.pointee.flags |= AVFMT_FLAG_CUSTOM_IO
/// // after avformat_close_input and avio_context_free:
/// CoreAVIO.release(opaque)
/// ```
///
/// `AVIOContext.interrupt` is not used by custom I/O: to give up on a
/// stream (closing the player during a slow SMB read) call
/// `CoreByteStream.cancel()`, then the next read fails with `AVERROR_EXIT`.
public enum CoreAVIO {
    /// Size of the AVIO buffer: FFmpeg reads at most this much per call.
    public static let bufferSize = 64 * 1024
    /// `AVSEEK_SIZE`: `seek` returns the size instead of seeking.
    public static let seekSize: Int32 = 0x10000
    /// `AVSEEK_FORCE`: a hint, ignored.
    public static let seekForce: Int32 = 0x20000
    /// `AVERROR_EOF` (`FFERRTAG('E','O','F',' ')`).
    public static let errorEOF: Int32 = -0x2046_4F45
    /// `AVERROR_EXIT` (`FFERRTAG('E','X','I','T')`): the reader was cancelled.
    public static let errorExit: Int32 = -0x5449_5845
    /// `AVERROR(EIO)`.
    public static let errorIO: Int32 = -EIO
    /// `AVERROR(EINVAL)`.
    public static let errorInvalid: Int32 = -EINVAL

    /// `int (*read_packet)(void *opaque, uint8_t *buf, int buf_size)`.
    public typealias ReadPacket = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt8>?, Int32) -> Int32
    /// `int64_t (*seek)(void *opaque, int64_t offset, int whence)`.
    public typealias Seek = @convention(c) (UnsafeMutableRawPointer?, Int64, Int32) -> Int64

    /// The `opaque` pointer for `avio_alloc_context`: keeps `stream` alive
    /// until `release`.
    public static func retain(_ stream: CoreByteStream) -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(stream).toOpaque()
    }

    /// Releases what `retain` returned, after the AVIO context is freed.
    public static func release(_ opaque: UnsafeMutableRawPointer) {
        Unmanaged<CoreByteStream>.fromOpaque(opaque).release()
    }

    private static func stream(_ opaque: UnsafeMutableRawPointer?) -> CoreByteStream? {
        opaque.map { Unmanaged<CoreByteStream>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Bytes read, `AVERROR_EOF` at the end, `AVERROR_EXIT` after cancel,
    /// `AVERROR(EIO)` on errors of the source.
    public static let readPacket: ReadPacket = { opaque, buffer, size in
        guard let stream = stream(opaque), let buffer, size > 0 else { return errorInvalid }
        do {
            let n = try stream.read(into: UnsafeMutableRawPointer(buffer), count: Int(size))
            return n == 0 ? errorEOF : Int32(n)
        } catch CoreByteStream.Failure.cancelled {
            return errorExit
        } catch {
            return errorIO
        }
    }

    /// `SEEK_SET`, `SEEK_CUR`, `SEEK_END` and `AVSEEK_SIZE`; the new
    /// position, or `AVERROR(EINVAL)` before the start or past the end.
    public static let seek: Seek = { opaque, offset, whence in
        guard let stream = stream(opaque) else { return Int64(errorInvalid) }
        let mode = whence & ~seekForce
        if mode == seekSize {
            return Int64(clamping: stream.size)
        }
        let base: Int64
        switch mode {
        case SEEK_SET: base = 0
        case SEEK_CUR: base = Int64(clamping: stream.position)
        case SEEK_END: base = Int64(clamping: stream.size)
        default: return Int64(errorInvalid)
        }
        let (target, overflow) = base.addingReportingOverflow(offset)
        guard !overflow, target >= 0, stream.seek(to: UInt64(target)) else { return Int64(errorInvalid) }
        return target
    }
}
