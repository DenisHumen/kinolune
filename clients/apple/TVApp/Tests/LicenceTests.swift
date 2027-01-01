// SPDX-License-Identifier: MPL-2.0
// BUG-734: Settings → About: the privacy policy and the licences that Apple,
// TMDB and the LGPL ask for are in the app itself.
import XCTest
@testable import TVApp

final class LicenceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("licences-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    func testThePolicyIsInTheLanguageOfTheApp() {
        XCTAssertEqual(KinoluneSite.privacyPolicy(language: "ru"), "https://kinolune.com/ru/privacy/")
        XCTAssertEqual(KinoluneSite.privacyPolicy(language: "uk-UA"), "https://kinolune.com/uk/privacy/")
        XCTAssertEqual(KinoluneSite.privacyPolicy(language: "de"), "https://kinolune.com/en/privacy/")
        XCTAssertEqual(KinoluneSite.privacyPolicy(language: nil), "https://kinolune.com/en/privacy/")
        XCTAssertEqual(KinoluneSite.readable("https://kinolune.com/en/privacy/"), "kinolune.com/en/privacy")
    }

    /// The texts are in the bundle (project.yml), also without the files of
    /// the framework.
    func testEveryNoticeHasItsText() throws {
        let notices = LicenceNotices.load(libmpv: nil)
        XCTAssertEqual(notices.libraries.map(\.title), ["libmpv", "FFmpeg", "libsmb2"])
        for library in notices.libraries {
            let text = library.text()
            XCTAssertTrue(text.contains("GNU LESSER GENERAL PUBLIC LICENSE"), library.title)
            XCTAssertTrue(text.contains("Source code: https://"), library.title)
        }
        XCTAssertEqual(notices.others.map(\.id), ["kinolune", "rust-crates", "lucide", "sintel"])
        for notice in notices.others where notice.crateTable == nil {
            XCTAssertEqual(notice.files.count, 1, notice.title)
        }
        XCTAssertTrue(try XCTUnwrap(notices.find("kinolune")).text().contains("Mozilla Public License"))
        XCTAssertTrue(try XCTUnwrap(notices.find("lucide")).text().contains("Lucide Icons and Contributors"))
        let crates = try XCTUnwrap(notices.find("rust-crates")).text()
        for name in ["\niroh ", "\nuniffi ", "\ntokio "] { XCTAssertTrue(crates.contains(name), name) }
        XCTAssertFalse(crates.contains("flutter_rust_bridge"))
        XCTAssertNil(notices.find("nothing"))
    }

    /// The build that plays here brings the licences of what is inside it.
    func testTheFrameworkBringsItsLicences() {
        let notices = LicenceNotices.load()
        for id in ["libmpv-dav1d", "libmpv-libass", "libmpv-MoltenVK"] {
            XCTAssertFalse(notices.find(id)?.text().isEmpty ?? true, id)
        }
    }

    func testFilesAreGroupedByTheirComponent() throws {
        for name in [
            "mpv-LICENSE.LGPL", "mpv-Copyright", "dav1d-COPYING", "freetype-FTL.TXT", "libdovi-crates.txt",
            "libdovi-crates-LICENSES.txt", "rust-std-COPYRIGHT-library.html", "BUILDINFO-tvos-arm64.txt",
        ] { try write(name, "text of " + name) }
        let found = LicenceNotices.components(in: folder).mapValues(\.count)
        XCTAssertEqual(found, ["mpv": 2, "dav1d": 1, "freetype": 1, "libdovi-crates": 2, "rust-std": 1])
        XCTAssertEqual(LicenceNotices.components(in: nil), [:])

        let notices = LicenceNotices.load(libmpv: folder)
        XCTAssertTrue(try XCTUnwrap(notices.find("mpv")).text().contains("text of mpv-LICENSE.LGPL"))
        XCTAssertNil(notices.find("libmpv-mpv"), "once, among the LGPL libraries")
        XCTAssertNotNil(notices.find("libmpv-dav1d"))
    }

    func testAWebPageIsReadAsText() {
        let html = "<html><head><title>x</title></head><body><h1>Notice</h1>\n<p>A &lt;b&gt; &amp;amp; C</p></body></html>"
        XCTAssertEqual(
            LicenceText.withoutTags(html).trimmingCharacters(in: .whitespacesAndNewlines), "Notice\nA <b> &amp; C"
        )
    }

    func testALongTextIsCutWithoutLosingALine() {
        let lines = (1 ... 100).map { $0.isMultiple(of: 9) ? "" : "line \($0)" }
        let blocks = LicenceText.blocks(lines.joined(separator: "\n"))
        XCTAssertTrue(blocks.allSatisfy { $0.split(separator: "\n").count <= 14 && !$0.isEmpty })
        XCTAssertGreaterThan(blocks.count, 6)
        XCTAssertEqual(
            blocks.flatMap { $0.split(separator: "\n").map(String.init) }, lines.filter { !$0.isEmpty }
        )
        XCTAssertEqual(LicenceText.blocks("\n \n"), [])
    }
}
