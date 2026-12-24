// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-002: sidecar subtitles (SRT, WebVTT) for engines that cannot
// load a subtitle file themselves. AVPlayer only shows subtitles that are
// part of the asset, so `AVPlayerEngine` parses the file here and hands the
// text of the active cue to the overlay of the player UI.
//
// Plain Swift, no Apple frameworks: tested on Linux too.

import Foundation

/// One subtitle cue: `text` is shown from `startMs` (inclusive) to `endMs`
/// (exclusive).
public struct SubtitleCue: Equatable, Sendable {
    public let startMs: UInt64
    public let endMs: UInt64
    /// Plain text without markup; lines separated by `\n`.
    public let text: String

    public init(startMs: UInt64, endMs: UInt64, text: String) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }
}

public enum SidecarSubtitleError: Error, Equatable {
    /// A format this parser does not read (ASS/SSA is drawn by libmpv).
    case unsupportedFormat(String)
    /// No cue could be read.
    case noCues
}

/// A parsed subtitle file: SubRip (`.srt`) or WebVTT (`.vtt`).
public struct SidecarSubtitles: Equatable, Sendable {
    public enum Format: String, Sendable {
        case srt
        case webvtt
    }

    public let format: Format
    /// Sorted by start time.
    public let cues: [SubtitleCue]

    /// FFmpeg spelling of the codec, for `Track.codec`.
    public var codecName: String {
        format == .srt ? "subrip" : "webvtt"
    }

    /// Parses `data` in any encoding `SubtitleText` knows.
    public static func parse(data: Data) throws -> SidecarSubtitles {
        try parse(SubtitleText.decode(data))
    }

    public static func parse(_ text: String) throws -> SidecarSubtitles {
        var body = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        // BUG-265: the empty line before a cue may hold spaces. One inside
        // the text of a cue stays: it is there to be seen.
        body = body.replacingOccurrences(of: "\n[^\\S\n]+(?=\n(?:[^\n]*\n)?[^\n]*-->)", with: "\n", options: .regularExpression)
        let head = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("[Script Info]") || head.hasPrefix("[V4") {
            throw SidecarSubtitleError.unsupportedFormat("ass")
        }
        let format: Format = head.hasPrefix("WEBVTT") ? .webvtt : .srt
        var cues: [SubtitleCue] = []
        for block in body.components(separatedBy: "\n\n") {
            if let cue = parseBlock(block, format: format) {
                cues.append(cue)
            }
        }
        guard !cues.isEmpty else { throw SidecarSubtitleError.noCues }
        // Stable sort: cues with the same start keep the file order.
        let sorted = cues.enumerated().sorted {
            ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset)
        }.map(\.element)
        return SidecarSubtitles(format: format, cues: sorted)
    }

    /// Text of every cue active at `ms`, in file order, joined by `\n`;
    /// `nil` when none is.
    public func text(atMs ms: UInt64) -> String? {
        var lines: [String] = []
        for cue in cues {
            if cue.startMs > ms { break }
            if ms < cue.endMs { lines.append(cue.text) }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: - Parsing

    private static func parseBlock(_ block: String, format: Format) -> SubtitleCue? {
        let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
        // WebVTT: NOTE, STYLE and REGION blocks have no cue timing line
        // before their text; a "-->" inside a NOTE is not a cue.
        if format == .webvtt, let first = lines.first(where: { !$0.isEmpty }),
           first.hasPrefix("NOTE") || first.hasPrefix("STYLE") || first.hasPrefix("REGION") {
            return nil
        }
        let parts = lines[timing].components(separatedBy: "-->")
        guard parts.count == 2,
              let start = timestamp(parts[0]),
              let endToken = parts[1].split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
              let end = timestamp(String(endToken)),
              end > start
        else { return nil }
        let text = lines[(timing + 1)...]
            .map { clean($0, format: format) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return SubtitleCue(startMs: start, endMs: end, text: text)
    }

    /// `HH:MM:SS,mmm`, `HH:MM:SS.mmm` or `MM:SS.mmm`; hours may have more
    /// digits, the fraction fewer (`0:00:01.5` is 1500 ms).
    static func timestamp(_ raw: String) -> UInt64? {
        let value = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let clock = value.split(separator: ".", omittingEmptySubsequences: false)
        guard clock.count <= 2 else { return nil }
        let fields = clock[0].split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2 || fields.count == 3 else { return nil }
        var numbers: [UInt64] = []
        for field in fields {
            guard !field.isEmpty, field.allSatisfy(\.isASCII), let n = UInt64(field) else { return nil }
            numbers.append(n)
        }
        if fields.count == 2 { numbers.insert(0, at: 0) }
        guard numbers[1] < 60, numbers[2] < 60 else { return nil }
        var millis: UInt64 = 0
        if clock.count == 2 {
            let digits = clock[1].prefix(3)
            guard !digits.isEmpty, digits.allSatisfy(\.isASCII), let n = UInt64(digits) else { return nil }
            millis = n * [100, 10, 1][digits.count - 1]
        }
        return ((numbers[0] * 60 + numbers[1]) * 60 + numbers[2]) * 1000 + millis
    }

    /// Strips markup: HTML-like tags (`<i>`, `<c.yellow>`, `<00:01.000>`),
    /// ASS override blocks in SRT (`{\an8}`) and WebVTT entities. Other
    /// brackets are text (BUG-265): `<<Bonjour>>`, `I <3 you`, `{laughs}`.
    static func clean(_ line: String, format: Format) -> String {
        var out = ""
        var rest = Substring(line)
        while let ch = rest.first {
            if let end = markupEnd(rest, format: format) {
                rest = rest[rest.index(after: end)...]
            } else {
                out.append(ch)
                rest.removeFirst()
            }
        }
        if format == .webvtt || out.contains("&") {
            for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", "\u{00A0}"), ("&lrm;", "\u{200E}"),
                                   ("&rlm;", "\u{200F}"), ("&amp;", "&")] {
                out = out.replacingOccurrences(of: entity, with: char)
            }
        }
        return out
    }

    /// Tags of WebVTT and those met in SRT files. Any other word in angle
    /// brackets is text: `<<Bonjour>>`, `<Anna>`.
    private static let tags: Set<String> = [
        "b", "i", "u", "s", "c", "v", "lang", "ruby", "rt",
        "font", "em", "strong", "strike", "span", "br", "p", "div",
    ]

    /// The closing bracket of the markup that `text` starts with, if it does.
    private static func markupEnd(_ text: Substring, format: Format) -> Substring.Index? {
        guard let bracket = text.first else { return nil }
        let body = text.dropFirst()
        switch bracket {
        case "<":
            let inside = body.first == "/" ? body.dropFirst() : body
            let name = inside.prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) })
            guard let after = inside.dropFirst(name.count).first else { return nil }
            let isTag = tags.contains(name.lowercased())
                ? after.isWhitespace || after == "." || after == "/" || after == ">"
                : format == .webvtt && after == ":" && name.first?.isNumber == true
            return isTag ? body.firstIndex(of: ">") : nil
        case "{" where format == .srt && body.first == "\\":
            return body.firstIndex(of: "}")
        default:
            return nil
        }
    }
}
