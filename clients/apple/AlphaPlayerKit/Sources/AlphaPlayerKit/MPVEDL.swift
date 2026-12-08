// SPDX-License-Identifier: MPL-2.0
// LIB-020 / ADR-0043: a split movie (CD1, CD2, ...) plays in libmpv as one
// `edl://` timeline. `MPVEngine` rewrites each part the core serves to
// `pa-core://` (PLAY-APL-003), so the parts are read in-process like a
// single file, not through mpv's HTTP client to the loopback proxy.

import Foundation

/// Builds and reads the `edl://` URIs of split movies: entries
/// `%<bytes>%<uri>` separated by `;` (the length form keeps `;` and `,` in
/// URIs safe; mpv counts the UTF-8 bytes).
public enum MPVEDL {
    static let scheme = "edl://"

    /// One timeline of `parts` in order; a single part is returned as is.
    public static func uri(parts: [String]) -> String {
        guard parts.count > 1 else { return parts.first ?? "" }
        return scheme + parts.map { "%\($0.utf8.count)%\($0)" }.joined(separator: ";")
    }

    /// The parts of an `edl://` URI written by `uri(parts:)`; nil for any
    /// other URI or an entry this form does not cover (start/length
    /// parameters, a bare file name), which is then left to mpv untouched.
    public static func parts(of uri: String) -> [String]? {
        guard uri.hasPrefix(scheme) else { return nil }
        let bytes = Array(uri.utf8.dropFirst(scheme.utf8.count))
        var parts: [String] = []
        var i = 0
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "%") else { return nil }
            var j = i + 1
            var length = 0
            while j < bytes.count, let digit = Self.digit(bytes[j]) {
                length = length * 10 + digit
                guard length <= bytes.count else { return nil }
                j += 1
            }
            guard j > i + 1, j < bytes.count, bytes[j] == UInt8(ascii: "%") else { return nil }
            let start = j + 1
            let end = start + length
            guard end <= bytes.count, let part = String(bytes: bytes[start ..< end], encoding: .utf8) else {
                return nil
            }
            parts.append(part)
            i = end
            if i < bytes.count {
                guard bytes[i] == UInt8(ascii: ";") else { return nil }
                i += 1
                guard i < bytes.count else { return nil }
            }
        }
        return parts.isEmpty ? nil : parts
    }

    /// `uri` with every part passed through `transform`; nil when `uri` is
    /// not an `edl://` URI of `uri(parts:)`.
    public static func mapParts(of uri: String, _ transform: (String) -> String) -> String? {
        guard let parts = parts(of: uri), parts.count > 1 else { return nil }
        return Self.uri(parts: parts.map(transform))
    }

    private static func digit(_ byte: UInt8) -> Int? {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") ? Int(byte - UInt8(ascii: "0")) : nil
    }
}
