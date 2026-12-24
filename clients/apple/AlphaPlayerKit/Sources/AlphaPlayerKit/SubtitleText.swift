// SPDX-License-Identifier: MPL-2.0
// BUG-265: the encoding of subtitle files. Old Russian files are in
// Windows-1251, and our libmpv has nothing that recognises it (no uchardet),
// so every engine reads the text through here. The same rules are in
// `subtitle_text.dart` of the Flutter player.
//
// Plain Swift, no Apple frameworks: tested on Linux too.

import Foundation

enum SubtitleText {
    private enum Encoding {
        case utf8, utf16(bigEndian: Bool), windows1251, windows1252
    }

    /// The text of a subtitle file: UTF-8 or UTF-16 with a byte order mark,
    /// UTF-8, else Windows-1251 when the letters look Cyrillic, else
    /// Windows-1252 (Latin-1 with the quotes and dashes of Windows).
    static func decode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        return decode(bytes, detect(bytes))
    }

    /// The text in UTF-8 for a player that reads nothing else; `nil` when
    /// `data` is UTF-8 already.
    static func recoded(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        let encoding = detect(bytes)
        if case .utf8 = encoding { return nil }
        return Data(decode(bytes, encoding).utf8)
    }

    private static func decode(_ bytes: [UInt8], _ encoding: Encoding) -> String {
        switch encoding {
        case .utf8:
            // A damaged character does not make the rest unreadable.
            return String(decoding: bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? bytes[3...] : bytes[...], as: UTF8.self)
        case let .utf16(bigEndian):
            let units = stride(from: 2, to: bytes.count - 1, by: 2).map { i -> UInt16 in
                let (first, second) = (UInt16(bytes[i]), UInt16(bytes[i + 1]))
                return bigEndian ? first << 8 | second : second << 8 | first
            }
            return String(decoding: units, as: UTF16.self)
        case .windows1251:
            // 0x98 is the one byte that Windows-1251 does not have.
            let known = Data(bytes.map { $0 == 0x98 ? UInt8(ascii: "?") : $0 })
            return String(data: known, encoding: .windowsCP1251) ?? latin(bytes)
        case .windows1252:
            return latin(bytes)
        }
    }

    private static func latin(_ bytes: [UInt8]) -> String {
        let data = Data(bytes)
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func detect(_ bytes: [UInt8]) -> Encoding {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return .utf8 }
        if bytes.starts(with: [0xFF, 0xFE]) { return .utf16(bigEndian: false) }
        if bytes.starts(with: [0xFE, 0xFF]) { return .utf16(bigEndian: true) }
        if isUTF8(bytes) { return .utf8 }
        return isCyrillic(bytes) ? .windows1251 : .windows1252
    }

    /// Whether the characters beyond ASCII are UTF-8, all or most of them: a
    /// file with a few damaged ones is still UTF-8.
    private static func isUTF8(_ bytes: [UInt8]) -> Bool {
        var good = 0
        var bad = 0
        var i = 0
        while i < bytes.count {
            let tail: Int
            switch bytes[i] {
            case 0x00 ... 0x7F:
                i += 1
                continue
            case 0xC2 ... 0xDF: tail = 1
            case 0xE0 ... 0xEF: tail = 2
            case 0xF0 ... 0xF4: tail = 3
            default: tail = 0
            }
            if tail > 0, i + tail < bytes.count, bytes[(i + 1) ... (i + tail)].allSatisfy({ $0 & 0xC0 == 0x80 }) {
                good += 1
                i += tail + 1
            } else {
                bad += 1
                i += 1
            }
        }
        return bad == 0 || good > bad
    }

    /// Cyrillic words are runs of bytes from 0xC0 up; in a Latin text such a
    /// byte is an accented letter between ASCII ones, seldom two in a row
    /// («größer», «ação»). The ASCII around, such as the headers and tags of
    /// an ASS file, says nothing.
    private static func isCyrillic(_ bytes: [UInt8]) -> Bool {
        // Ў ў Ґ Ё Є Ї І і ґ ё є ї, which stand apart from the alphabet.
        let apart: Set<UInt8> = [0xA1, 0xA2, 0xA5, 0xA8, 0xAA, 0xAF, 0xB2, 0xB3, 0xB4, 0xB8, 0xBA, 0xBF]
        var letters = 0
        var inWords = 0
        var run = 0
        var runLetters = 0
        func endRun() {
            letters += runLetters
            if run >= 3 { inWords += runLetters }
            run = 0
            runLetters = 0
        }
        for byte in bytes {
            if byte >= 0xC0 {
                run += 1
                runLetters += 1
            } else if apart.contains(byte) {
                run += 1
            } else if run > 0 {
                endRun()
            }
        }
        endRun()
        return inWords > 0 && inWords * 4 >= letters
    }
}

/// A subtitle file whose text a player may need in another encoding.
struct SubtitleFile: Equatable {
    let url: URL
    /// Name for a copy: players tell the format and the title by it.
    let name: String

    /// `nil` for pictures (`.sup`, `.idx` with `.sub`), unknown formats and
    /// addresses that only the player can open. The address of a server may
    /// lack the extension: then `title`, the name of the file, has it.
    init?(uri: String, title: String?) {
        let address: URL? = uri.contains("://") ? URL(string: uri) : URL(fileURLWithPath: uri)
        guard !uri.isEmpty, let url = address, url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let name = [url.lastPathComponent, title ?? ""].first(where: Self.isText)
        else { return nil }
        self.url = url
        self.name = name.replacingOccurrences(of: "/", with: "_")
    }

    private static func isText(_ name: String) -> Bool {
        ["srt", "vtt", "ass", "ssa"].contains(NSString(string: name).pathExtension.lowercased())
    }

    /// The text in UTF-8; `nil` when it is UTF-8 already, or the file cannot
    /// be read. Blocks: reads the file or downloads it.
    func recoded() -> Data? {
        (try? Data(contentsOf: url)).flatMap(SubtitleText.recoded)
    }
}

/// UTF-8 copies of subtitle files in the temporary folder, for a player that
/// takes only addresses. Not thread-safe.
final class SubtitleCopies {
    private(set) var folders: [URL] = []

    /// Writes `text` and gives the path of the copy.
    func write(_ text: Data, name: String) throws -> String {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("kinolune-subtitles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        let copy = folder.appendingPathComponent(name)
        try text.write(to: copy)
        return copy.path
    }

    func removeAll() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
    }

    deinit { removeAll() }
}
