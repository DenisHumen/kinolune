// SPDX-License-Identifier: MPL-2.0
// TV-006: every tab keeps its own navigation stack.
@testable import TVApp
import XCTest

@MainActor
final class AppRouterTests: XCTestCase {
    func testStartsOnHomeWithEmptyStacks() {
        let router = AppRouter()
        XCTAssertEqual(router.selection, .home)
        for tab in AppTab.allCases { XCTAssertTrue(router.stack(of: tab).isEmpty) }
    }

    func testTabsKeepSeparateStacks() {
        let router = AppRouter()
        router.open(.item(id: "m1"), in: .movies)
        XCTAssertEqual(router.selection, .movies)
        router.open(.season(showID: "s1", number: 2), in: .tvShows)
        router.open(.item(id: "e1"))
        XCTAssertEqual(router.stack(of: .movies), [.item(id: "m1")])
        XCTAssertEqual(router.stack(of: .tvShows), [.season(showID: "s1", number: 2), .item(id: "e1")])

        router.selection = .movies
        XCTAssertTrue(router.pop())
        XCTAssertFalse(router.pop())
        XCTAssertEqual(router.stack(of: .tvShows).count, 2)

        router.popToRoot(in: .tvShows)
        XCTAssertTrue(router.stack(of: .tvShows).isEmpty)
    }

    // BUG-261: a source added after the user has left its form closes
    // nothing else.
    func testAPageIsClosedOnlyWhileItIsOnTop() {
        let router = AppRouter(sound: { _ in })
        router.open(.setup, in: .settings)
        router.open(.item(id: "m1"), in: .home)
        router.close(.addSource, in: .settings, visit: router.visit(of: .addSource))
        XCTAssertEqual(router.stack(of: .settings), [.setup])
        XCTAssertEqual(router.stack(of: .home), [.item(id: "m1")])

        router.open(.addSource, in: .settings)
        let first = router.visit(of: .addSource)
        router.pop(in: .settings)
        router.open(.addSource, in: .settings)
        // The form opened again is another one: what is typed there stays.
        router.close(.addSource, in: .settings, visit: first)
        XCTAssertEqual(router.stack(of: .settings), [.setup, .addSource])
        router.selection = .home
        router.close(.addSource, in: .settings, visit: router.visit(of: .addSource))
        XCTAssertEqual(router.stack(of: .settings), [.setup])
        XCTAssertEqual(router.stack(of: .home), [.item(id: "m1")])
    }

    func testPathBindingWritesTheTabStack() {
        let router = AppRouter()
        let binding = router.path(for: .home)
        binding.wrappedValue = [.item(id: "x")]
        XCTAssertEqual(router.stack(of: .home), [.item(id: "x")])
        XCTAssertTrue(router.stack(of: .search).isEmpty)
    }
}
