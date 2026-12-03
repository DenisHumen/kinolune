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
