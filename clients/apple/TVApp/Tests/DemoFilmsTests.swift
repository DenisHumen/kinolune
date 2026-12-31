// SPDX-License-Identifier: MPL-2.0
// DOC-014: the films of the README screenshots.
@testable import TVApp
import XCTest

final class DemoFilmsTests: XCTestCase {
    func testOnlyWithTheArgumentAndADirectory() {
        XCTAssertNil(DemoFilms.current)
        XCTAssertNil(DemoFilms(arguments: ["app", "-fixture-library"]))
        XCTAssertNil(DemoFilms(arguments: ["app", "-demo-films"]))
        XCTAssertNotNil(DemoFilms(arguments: ["app", "-demo-films", "/films"]))
    }

    func testHomeStartsWithWhatIsBeingWatched() {
        let home = DemoFilms(pictures: URL(fileURLWithPath: "/films")).home
        XCTAssertEqual(home.continueWatching.map(\.id), ["m1", "e112", "m4"])
        XCTAssertEqual(home.lead.first?.title, "Sintel")
        XCTAssertEqual(home.recentMovies.count, 6)
    }

    /// Every picture is one of the Flutter demo library.
    func testPicturesAreInTheRepository() throws {
        let films = URL(fileURLWithPath: #filePath)
            .appendingPathComponent("../../../../flutter/app/assets/demo-films").standardizedFileURL
        guard FileManager.default.fileExists(atPath: films.path) else { throw XCTSkip("no repository here") }
        let demo = DemoFilms(pictures: films)
        for item in demo.movies + [demo.show] + demo.episodes {
            for url in [item.posterURL, item.backdropURL].compactMap(\.self) {
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
            }
        }
    }

    func testFilesAreReadOnlyByTheDemoSource() async throws {
        await XCTAssertThrowsAsync { try await DemoImageSource().fetchImage("https://example.invalid/a.jpg") }
        await XCTAssertThrowsAsync { try await URLSessionImageSource().fetchImage("file:///films/a.jpg") }
    }

    private func XCTAssertThrowsAsync(_ body: () async throws -> Data, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("no error", line: line)
        } catch {}
    }
}
