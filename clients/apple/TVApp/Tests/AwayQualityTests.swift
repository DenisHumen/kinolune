// SPDX-License-Identifier: MPL-2.0
// SUB-053: which quality a film of the own server gets away from home.
import PACore
import XCTest

@testable import TVApp

final class AwayQualityTests: XCTestCase {
    private func link(
        away: Bool = true, relayed: Bool = false, cap: UInt32? = nil, speed: UInt32? = nil
    ) -> AwayLink {
        AwayLink(away: away, relayed: relayed, capKbps: cap, linkKbps: speed)
    }

    /// The film plays at `kbps` since second 0.
    private func rule(file: UInt32?, kbps: UInt32? = nil) -> AwayQuality {
        var rule = AwayQuality(fileKbps: file)
        rule.opened(kbps: kbps, at: 0)
        return rule
    }

    /// The first answer while the film waits for data, and its second.
    private func stop(
        _ rule: inout AwayQuality, from: Int, to: Int, playing: Bool = true, link: AwayLink
    ) -> (second: Int, kbps: UInt32)? {
        for second in from ... to {
            if let step = rule.sample(at: TimeInterval(second), playing: playing, buffering: true, link: link) {
                return (second, step)
            }
        }
        return nil
    }

    func testAtHomeNothingChanges() {
        let home = link(away: false, speed: 500)
        var rule = rule(file: 20000)
        XCTAssertNil(rule.first(home))
        XCTAssertNil(stop(&rule, from: 1, to: 100, link: home))
    }

    func testTheWayDecidesHowAFilmBegins() {
        let relay = link(relayed: true, cap: 4000)
        XCTAssertEqual(rule(file: 20000).first(relay), 4000)
        XCTAssertNil(rule(file: 3000).first(relay), "the file fits")
        XCTAssertEqual(rule(file: 20000).first(link(speed: 3000)), 2000)
        XCTAssertEqual(rule(file: 20000).first(link(relayed: true, cap: 4000, speed: 2000)), 1200)
        XCTAssertEqual(rule(file: 20000).first(link(speed: 300)), 700, "the lowest there is")
        XCTAssertNil(rule(file: 20000).first(link()), "nothing is known")
        XCTAssertNil(rule(file: 600).first(link(speed: 300)), "no step is smaller than the file")
        // A cap of a relay that is not used says nothing.
        XCTAssertNil(rule(file: 20000).first(link(cap: 4000)))
        XCTAssertEqual(rule(file: nil).first(relay), 4000)
        XCTAssertNil(rule(file: nil).first(link(speed: 3000)))
    }

    func testAStopOfFourSecondsGivesTheNextStep() {
        var file = rule(file: 20000)
        let first = stop(&file, from: 10, to: 30, link: link())
        XCTAssertEqual(first?.second, 14)
        XCTAssertEqual(first?.kbps, 8000)
        var narrow = rule(file: 20000)
        XCTAssertEqual(stop(&narrow, from: 10, to: 30, link: link(speed: 3000))?.kbps, 2000)
        var low = rule(file: 20000, kbps: 4000)
        XCTAssertEqual(stop(&low, from: 10, to: 30, link: link())?.kbps, 2000)
        var lower = rule(file: 20000, kbps: 4000)
        XCTAssertEqual(stop(&lower, from: 10, to: 30, link: link(speed: 1000))?.kbps, 700)
    }

    func testThreeShortStopsInAMinuteGiveTheNextStep() {
        func stops(at seconds: [Int]) -> UInt32? {
            var rule = rule(file: 20000, kbps: 4000)
            for second in 1 ... 200 {
                let step = rule.sample(
                    at: TimeInterval(second), playing: true, buffering: seconds.contains(second), link: link()
                )
                if let step { return step }
            }
            return nil
        }
        XCTAssertEqual(stops(at: [20, 30, 40]), 2000)
        XCTAssertNil(stops(at: [20, 30]))
        XCTAssertNil(stops(at: [20, 60, 100]), "too far apart")
    }

    func testTheFirstSecondsAndAPauseDoNotCount() {
        var rule = rule(file: 20000)
        XCTAssertNil(stop(&rule, from: 1, to: 7, link: link()))
        XCTAssertNil(stop(&rule, from: 8, to: 11, link: link()))
        XCTAssertNotNil(stop(&rule, from: 12, to: 12, link: link()))
        var paused = self.rule(file: 20000)
        XCTAssertNil(stop(&paused, from: 10, to: 60, playing: false, link: link()))
        // Moved to another place: it waits for data in any case.
        paused.moved(at: 60)
        XCTAssertNil(stop(&paused, from: 61, to: 67, link: link()))
    }

    func testARefusalHoldsFiveMinutes() {
        var rule = rule(file: 20000)
        rule.refused(at: 20)
        XCTAssertNil(rule.kbps)
        XCTAssertNil(stop(&rule, from: 30, to: 319, link: link()))
        XCTAssertEqual(stop(&rule, from: 320, to: 330, link: link())?.kbps, 8000)
    }

    func testTheLowestStepStays() {
        var rule = rule(file: 20000, kbps: 700)
        XCTAssertNil(stop(&rule, from: 10, to: 200, link: link(speed: 100)))
    }
}
