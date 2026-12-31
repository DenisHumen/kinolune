// SPDX-License-Identifier: MPL-2.0
// DSN-055: how dark the cards beside the focused one are, and which card
// has the focus when a film stands in two rows.
@testable import TVApp
import XCTest

@MainActor
final class LampTests: XCTestCase {
    private func film(_ id: String) -> TVItem {
        TVItem(id: id, kind: .movie, title: id)
    }

    func testOnlyTheFocusedCardHasNoVeil() {
        XCTAssertEqual(CardLight.veil(CardLight.neighbour, focused: true), 0)
        XCTAssertEqual(CardLight.veil(CardLight.neighbour, focused: false), 0.28, accuracy: 0.0001)
        XCTAssertEqual(CardLight.veil(0, focused: false), 0)
    }

    /// A watched card is dark already: beside the lamp it does not get darker
    /// than the rest of the row.
    func testTheTwoDarknessesAreNotAdded() {
        XCTAssertEqual(CardLight.veil(CardLight.neighbour, focused: false, watchedDim: 0.72), 0, accuracy: 0.0001)
        XCTAssertEqual(CardLight.veil(CardLight.wall, focused: false, watchedDim: 0.72), 0)
        let deep = CardLight.veil(0.65, focused: false, watchedDim: 0.72)
        XCTAssertEqual(0.72 * (1 - deep), 0.35, accuracy: 0.0001)
        // TV-020: on the wall a watched poster still differs from the rest.
        XCTAssertGreaterThan((1 - CardLight.wall) / 0.72, 1.15)
    }

    func testAFilmInTwoRowsIsTwoCards() async {
        let dwell = FocusDwell()
        let film = film("m1")
        dwell.changed(film, row: "continue", focused: true)
        // The next card may report first …
        dwell.changed(film, row: "movies", focused: true)
        dwell.changed(film, row: "continue", focused: false)
        XCTAssertEqual(dwell.place, CardPlace(row: "movies", id: "m1"))
        XCTAssertTrue(dwell.lit)
        // … or last: the light does not blink between the two.
        dwell.changed(film, row: "movies", focused: false)
        XCTAssertNil(dwell.place)
        XCTAssertTrue(dwell.lit)
        dwell.changed(film, row: "continue", focused: true)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(dwell.lit)
        XCTAssertEqual(dwell.shown?.id, "m1")
    }

    func testTheLightGoesOutWhenTheFocusLeavesTheCards() async {
        let dwell = FocusDwell()
        dwell.changed(film("m1"), row: "grid", focused: true)
        dwell.changed(film("m1"), row: "grid", focused: false)
        for _ in 0 ..< 40 where dwell.lit { try? await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(dwell.lit)
        XCTAssertEqual(dwell.shown?.id, "m1", "the page keeps the last film")
    }
}
