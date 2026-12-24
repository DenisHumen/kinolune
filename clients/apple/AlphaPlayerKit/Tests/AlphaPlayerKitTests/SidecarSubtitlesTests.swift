// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-002: sidecar subtitles for AVPlayer (SRT, WebVTT). Plain Swift:
// also runs on Linux (scripts/linux-dev-test.sh).

@testable import AlphaPlayerKit
import Foundation
import XCTest

final class SidecarSubtitlesTests: XCTestCase {
    func testParsesSubRip() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:03,500
        <i>Hello</i>
        world

        2
        00:00:05,000 --> 00:00:07,000
        {\\an8}Top line
        """
        let subs = try SidecarSubtitles.parse(srt)
        XCTAssertEqual(subs.format, .srt)
        XCTAssertEqual(subs.codecName, "subrip")
        XCTAssertEqual(subs.cues, [
            SubtitleCue(startMs: 1_000, endMs: 3_500, text: "Hello\nworld"),
            SubtitleCue(startMs: 5_000, endMs: 7_000, text: "Top line"),
        ])
    }

    func testParsesWebVTTWithSettingsNotesAndEntities() throws {
        let vtt = """
        WEBVTT - with a title

        NOTE this --> is not a cue

        STYLE
        ::cue { color: yellow }

        intro
        00:01.500 --> 00:04.000 align:start position:10%
        <c.yellow>Fish &amp; chips</c> &lt;3

        01:00:00.000 --> 01:00:02.250
        <v Anna>Late line
        """
        let subs = try SidecarSubtitles.parse(vtt)
        XCTAssertEqual(subs.format, .webvtt)
        XCTAssertEqual(subs.codecName, "webvtt")
        XCTAssertEqual(subs.cues, [
            SubtitleCue(startMs: 1_500, endMs: 4_000, text: "Fish & chips <3"),
            SubtitleCue(startMs: 3_600_000, endMs: 3_602_250, text: "Late line"),
        ])
    }

    func testWindowsLineEndingsAndByteOrderMark() throws {
        let srt = "\u{FEFF}1\r\n00:00:00,500 --> 00:00:04,000\r\nExternal subtitle\r\n\r\n"
        let subs = try SidecarSubtitles.parse(data: Data(srt.utf8))
        XCTAssertEqual(subs.cues, [SubtitleCue(startMs: 500, endMs: 4_000, text: "External subtitle")])
    }

    // MARK: BUG-265

    private func srt(_ text: String, _ encoding: String.Encoding) throws -> Data {
        try XCTUnwrap("1\r\n00:00:00,500 --> 00:00:04,000\r\n\(text)\r\n".data(using: encoding))
    }

    func testOldEncodings() throws {
        let lines: [(String, String.Encoding)] = [
            ("Ёлки-палки", .windowsCP1251),
            ("Її тут немає, і все", .windowsCP1251),
            ("Où est-il passé ?", .isoLatin1),
            ("Für größere Füße", .isoLatin1),
            ("Não, a situação é má", .isoLatin1),
            ("“Où ça…”", .windowsCP1252),
            ("Ёлки-палки", .utf8),
        ]
        for (text, encoding) in lines {
            XCTAssertEqual(try SidecarSubtitles.parse(data: srt(text, encoding)).cues.map(\.text), [text])
        }
    }

    func testUTF16WithAByteOrderMark() throws {
        let marks: [(String.Encoding, [UInt8])] = [(.utf16LittleEndian, [0xFF, 0xFE]), (.utf16BigEndian, [0xFE, 0xFF])]
        for (encoding, mark) in marks {
            let data = try Data(mark) + srt("Ёлки-палки", encoding)
            XCTAssertEqual(try SidecarSubtitles.parse(data: data).cues.map(\.text), ["Ёлки-палки"])
            // Cut in the middle of the last character.
            XCTAssertEqual(try SidecarSubtitles.parse(data: data.dropLast()).cues.map(\.text), ["Ёлки-палки"])
        }
    }

    func testDamagedFilesStayReadable() throws {
        var utf8 = try srt("Ёлки-палки", .utf8)
        utf8.append(contentsOf: [0xFF, 0x0D, 0x0A])
        XCTAssertEqual(try SidecarSubtitles.parse(data: utf8).cues.map(\.text), ["Ёлки-палки\n\u{FFFD}"])
        XCTAssertNil(SubtitleText.recoded(utf8), "libmpv reads the file itself")
        var old = try srt("Ёлки-палки", .windowsCP1251)
        old.append(contentsOf: [0x98, 0x0D, 0x0A])
        XCTAssertEqual(try SidecarSubtitles.parse(data: old).cues.map(\.text), ["Ёлки-палки\n?"])
    }

    func testOnlyOtherEncodingsAreRecoded() throws {
        XCTAssertNil(SubtitleText.recoded(try srt("Ёлки-палки", .utf8)))
        XCTAssertNil(SubtitleText.recoded(Data([0xEF, 0xBB, 0xBF]) + (try srt("Ёлки-палки", .utf8))))
        XCTAssertNil(SubtitleText.recoded(Data()))
        XCTAssertEqual(SubtitleText.recoded(try srt("Ёлки-палки", .windowsCP1251)), try srt("Ёлки-палки", .utf8))
    }

    func testWhichFilesAreText() {
        XCTAssertEqual(SubtitleFile(uri: "/films/a b.SRT", title: nil)?.name, "a b.SRT")
        XCTAssertEqual(SubtitleFile(uri: "file:///films/a%20b.ass", title: "Signs")?.url.path, "/films/a b.ass")
        XCTAssertEqual(SubtitleFile(uri: "http://127.0.0.1/f/1.srt?token=x", title: nil)?.name, "1.srt")
        XCTAssertEqual(SubtitleFile(uri: "http://127.0.0.1/f/1", title: "a/b.vtt")?.name, "a_b.vtt")
        XCTAssertNil(SubtitleFile(uri: "/films/a.sup", title: nil))
        XCTAssertNil(SubtitleFile(uri: "/films/a.sub", title: nil))
        XCTAssertNil(SubtitleFile(uri: "edl://a.srt", title: "a.srt"))
        XCTAssertNil(SubtitleFile(uri: "", title: "a.srt"))
    }

    func testCopiesAreDeleted() throws {
        let copies = SubtitleCopies()
        let path = try copies.write(Data("text".utf8), name: "a.srt")
        XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, "a.srt")
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "text")
        copies.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(copies.folders.isEmpty)
    }

    func testAnEmptyLineWithSpacesSeparatesCues() throws {
        for separator in ["\n \n", "\n\t\n", "\r\n  \r\n", "\n \n \n"] {
            let subs = try SidecarSubtitles.parse(
                "1\n00:00:01,000 --> 00:00:02,000\nFirst\(separator)2\n00:00:03,000 --> 00:00:04,000\nSecond\n"
            )
            XCTAssertEqual(subs.cues, [
                SubtitleCue(startMs: 1_000, endMs: 2_000, text: "First"),
                SubtitleCue(startMs: 3_000, endMs: 4_000, text: "Second"),
            ])
        }
    }

    func testBracketsThatAreNotMarkupStay() {
        for text in ["<<Bonjour>>", "<Anna> Hi", "<i'm> here", "I <3 you", "{laughs} Hi", "a < b", "<", "</", "{", "{\\an8", "<i"] {
            XCTAssertEqual(SidecarSubtitles.clean(text, format: .srt), text)
        }
        XCTAssertEqual(SidecarSubtitles.clean("<<Bonjour>> <3", format: .webvtt), "<<Bonjour>> <3")
        XCTAssertEqual(SidecarSubtitles.clean("<<I>Bonjour</I>><br/>", format: .srt), "<Bonjour>")
        XCTAssertEqual(SidecarSubtitles.clean("{\\an8}<i>Up</i> <font color=\"#fff\">there</font>", format: .srt), "Up there")
        XCTAssertEqual(SidecarSubtitles.clean("<v Anna>One <00:01.000><c.yellow>two</c>", format: .webvtt), "One two")
    }

    func testTextAtTimeJoinsOverlappingCues() throws {
        let subs = try SidecarSubtitles.parse("""
        1
        00:00:02,000 --> 00:00:06,000
        Second

        2
        00:00:01,000 --> 00:00:03,000
        First
        """)
        // Sorted by start time.
        XCTAssertEqual(subs.cues.map(\.text), ["First", "Second"])
        XCTAssertNil(subs.text(atMs: 999))
        XCTAssertEqual(subs.text(atMs: 1_000), "First")
        XCTAssertEqual(subs.text(atMs: 2_500), "First\nSecond")
        XCTAssertEqual(subs.text(atMs: 3_000), "Second", "end is exclusive")
        XCTAssertNil(subs.text(atMs: 6_000))
    }

    func testSkipsBrokenCues() throws {
        let subs = try SidecarSubtitles.parse("""
        1
        00:00:05,000 --> 00:00:04,000
        Ends before it starts

        2
        00:00:xx,000 --> 00:00:06,000
        Bad time

        3
        00:00:07,000 --> 00:00:08,000

        4
        00:00:09,000 --> 00:00:10,000
        Good
        """)
        XCTAssertEqual(subs.cues, [SubtitleCue(startMs: 9_000, endMs: 10_000, text: "Good")])
    }

    func testRejectsAssAndEmptyFiles() {
        XCTAssertThrowsError(try SidecarSubtitles.parse("[Script Info]\nTitle: x\n")) {
            XCTAssertEqual($0 as? SidecarSubtitleError, .unsupportedFormat("ass"))
        }
        XCTAssertThrowsError(try SidecarSubtitles.parse("")) {
            XCTAssertEqual($0 as? SidecarSubtitleError, .noCues)
        }
        XCTAssertThrowsError(try SidecarSubtitles.parse("WEBVTT\n\n")) {
            XCTAssertEqual($0 as? SidecarSubtitleError, .noCues)
        }
    }

    func testTimestamps() {
        XCTAssertEqual(SidecarSubtitles.timestamp("00:00:01,000"), 1_000)
        XCTAssertEqual(SidecarSubtitles.timestamp(" 01:02:03.004 "), 3_723_004)
        XCTAssertEqual(SidecarSubtitles.timestamp("02:03.5"), 123_500)
        XCTAssertEqual(SidecarSubtitles.timestamp("100:00:00.000"), 360_000_000)
        XCTAssertNil(SidecarSubtitles.timestamp("00:61:00.000"))
        XCTAssertNil(SidecarSubtitles.timestamp("1.5"))
        XCTAssertNil(SidecarSubtitles.timestamp(""))
    }
}
