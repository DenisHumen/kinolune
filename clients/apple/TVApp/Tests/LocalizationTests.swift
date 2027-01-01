// SPDX-License-Identifier: MPL-2.0
// BUG-132: the app speaks Russian and Ukrainian. Both tables have the same
// keys with the same arguments, and the tabs are not left in English.
import XCTest
@testable import TVApp

final class LocalizationTests: XCTestCase {
    private func table(_ language: String) throws -> [String: String] {
        let path = try XCTUnwrap(Bundle.main.path(
            forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language
        ))
        return try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
    }

    /// The arguments of a format without their positions: `%1$@` is `%@`.
    private func arguments(_ format: String) -> [String] {
        let pattern = /%(?:\d+\$)?(@|lld|%)/
        return format.matches(of: pattern).map { String($0.1) }.sorted()
    }

    func testRussianAndUkrainianCoverTheSameStrings() throws {
        let ru = try table("ru")
        let uk = try table("uk")
        XCTAssertGreaterThan(ru.count, 130)
        XCTAssertEqual(Set(ru.keys), Set(uk.keys))
        for (key, text) in ru.merging(uk, uniquingKeysWith: { a, _ in a }) {
            XCTAssertFalse(text.isEmpty, key)
        }
        for table in [ru, uk] {
            for (key, text) in table {
                XCTAssertEqual(arguments(key), arguments(text), key)
            }
        }
    }

    /// BUG-734: the system asks for the local network in the same language.
    func testThePermissionTextIsTranslated() throws {
        var texts: Set<String> = []
        for language in ["ru", "uk"] {
            let path = try XCTUnwrap(Bundle.main.path(
                forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: language
            ))
            let strings = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
            texts.insert(try XCTUnwrap(strings["NSLocalNetworkUsageDescription"]))
        }
        XCTAssertEqual(texts.count, 2)
        XCTAssertFalse(texts.contains(Bundle.main.infoDictionary?["NSLocalNetworkUsageDescription"] as? String ?? ""))
    }

    func testTabsAreTranslated() throws {
        for language in ["ru", "uk"] {
            let strings = try table(language)
            for tab in AppTab.allCases where tab != .twitch {
                // The tests run in English: the title is the key.
                let text = try XCTUnwrap(strings[tab.title], tab.title)
                XCTAssertNotEqual(text, tab.title)
            }
        }
    }

    func testPluralsInRussian() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let ru = try XCTUnwrap(Bundle(path: path))
        let format = ru.localizedString(forKey: "%lld episodes", value: nil, table: nil)
        let locale = Locale(identifier: "ru")
        let texts = [1, 3, 13, 21].map { String(format: format, locale: locale, $0) }
        XCTAssertEqual(texts, ["1 серия", "3 серии", "13 серий", "21 серия"])
    }
}
