// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-003: libmpv reads files of sources from the core through its
// stream_cb API (<mpv/stream_cb.h>), without the loopback HTTP proxy.

import Foundation
import Libmpv

/// The mpv protocol `pa-core://` over a `ByteSourceResolver`.
///
/// `MPVEngine` registers it on its mpv core and loads
/// `pa-core://<original URI>` for every URI the resolver calls local; mpv
/// then calls back on its demuxer thread to open, read, seek, size, cancel
/// and close the file. The object must outlive the mpv core
/// (`mpv_terminate_destroy`), which `MPVEngine` guarantees by owning it.
final class MPVCoreStreamProtocol: @unchecked Sendable {
    static let scheme = "pa-core"
    private static let prefix = scheme + "://"

    let resolver: ByteSourceResolver
    private let lock = NSLock()
    private var lastErrors: [String: String] = [:]

    init(resolver: ByteSourceResolver) {
        self.resolver = resolver
    }

    /// The URI to give mpv: `pa-core://<uri>` when the resolver serves it,
    /// otherwise `nil` (mpv opens the URI itself).
    func mpvURI(for uri: String) -> String? {
        resolver.isLocal(uri) ? Self.prefix + uri : nil
    }

    /// The original URI of a `pa-core://` URI.
    static func originalURI(_ mpvURI: String) -> String? {
        mpvURI.hasPrefix(prefix) ? String(mpvURI.dropFirst(prefix.count)) : nil
    }

    /// Why the last open of `uri` failed (the core error), once.
    func takeOpenError(for uri: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return lastErrors.removeValue(forKey: uri)
    }

    private func recordOpenError(_ message: String, for uri: String) {
        lock.lock()
        // A handful at most: one per load that failed and was not reported.
        if lastErrors.count > 16 { lastErrors.removeAll() }
        lastErrors[uri] = message
        lock.unlock()
    }

    /// Registers the protocol on `mpv`; returns the mpv error code.
    func register(on mpv: OpaquePointer) -> Int32 {
        mpv_stream_cb_add_ro(mpv, Self.scheme, Unmanaged.passUnretained(self).toOpaque(), Self.openCallback)
    }

    /// Opens the stream for `mpv_stream_cb_open_ro_fn`: the reader or the
    /// mpv error code.
    func open(mpvURI: String) -> Result<CoreByteStream, Int32> {
        guard let uri = Self.originalURI(mpvURI) else {
            return .failure(mpvError(MPV_ERROR_LOADING_FAILED))
        }
        do {
            return .success(CoreByteStream(source: try resolver.open(uri)))
        } catch {
            recordOpenError(String(describing: error), for: uri)
            return .failure(mpvError(MPV_ERROR_LOADING_FAILED))
        }
    }

    // MARK: - C callbacks

    private static let openCallback: mpv_stream_cb_open_ro_fn = { userData, uri, info in
        guard let userData, let uri, let info else { return mpvError(MPV_ERROR_INVALID_PARAMETER) }
        let proto = Unmanaged<MPVCoreStreamProtocol>.fromOpaque(userData).takeUnretainedValue()
        switch proto.open(mpvURI: String(cString: uri)) {
        case let .failure(code):
            return code
        case let .success(stream):
            info.pointee.cookie = Unmanaged.passRetained(stream).toOpaque()
            info.pointee.read_fn = readCallback
            info.pointee.seek_fn = seekCallback
            info.pointee.size_fn = sizeCallback
            info.pointee.close_fn = closeCallback
            info.pointee.cancel_fn = cancelCallback
            return 0
        }
    }

    private static func stream(_ cookie: UnsafeMutableRawPointer?) -> CoreByteStream? {
        cookie.map { Unmanaged<CoreByteStream>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Bytes read, 0 at the end, -1 on errors (mpv retries or gives up).
    static let readCallback: mpv_stream_cb_read_fn = { cookie, buffer, count in
        guard let stream = stream(cookie), let buffer else { return -1 }
        let want = Int(clamping: count)
        do {
            return Int64(try stream.read(into: UnsafeMutableRawPointer(buffer), count: want))
        } catch {
            return -1
        }
    }

    /// The new position, or `MPV_ERROR_GENERIC` past the end.
    static let seekCallback: mpv_stream_cb_seek_fn = { cookie, offset in
        guard let stream = stream(cookie), offset >= 0, stream.seek(to: UInt64(offset)) else {
            return Int64(mpvError(MPV_ERROR_GENERIC))
        }
        return offset
    }

    static let sizeCallback: mpv_stream_cb_size_fn = { cookie in
        guard let stream = stream(cookie) else { return Int64(mpvError(MPV_ERROR_UNSUPPORTED)) }
        return Int64(clamping: stream.size)
    }

    static let cancelCallback: mpv_stream_cb_cancel_fn = { cookie in
        stream(cookie)?.cancel()
    }

    static let closeCallback: mpv_stream_cb_close_fn = { cookie in
        guard let cookie else { return }
        Unmanaged<CoreByteStream>.fromOpaque(cookie).release()
    }
}

/// An `mpv_error` as the `Int32` the C API returns.
func mpvError(_ error: mpv_error) -> Int32 {
    Int32(error.rawValue)
}
