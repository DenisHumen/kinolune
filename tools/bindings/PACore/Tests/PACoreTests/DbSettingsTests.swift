// SPDX-License-Identifier: MPL-2.0
// LIB-030 (1): on the Apple platforms the library writes durably (WAL,
// synchronous NORMAL, automatic checkpoints), and a checkpoint before the
// app goes to the background leaves no log behind.
import Foundation
import PACore
import XCTest

final class DbSettingsTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testTheLibraryWritesDurablyAndACheckpointEmptiesTheLog() throws {
        let db = dir.appendingPathComponent("kinolune-core.db")
        let library = try CoreLibraryBrowser.open(path: db.path)
        let settings = try library.dbSettings()
        XCTAssertEqual(settings.journalMode, "wal")
        XCTAssertEqual(settings.synchronous, 1, "NORMAL")
        XCTAssertGreaterThan(settings.walAutocheckpoint, 0)
        XCTAssertFalse(settings.sqliteVersion.isEmpty)

        // A write: entering the active profile again.
        let active = try library.activeProfile()
        _ = try library.switchProfile(id: active.id, pin: nil, parentToken: nil)
        XCTAssertTrue(try library.checkpoint(), "the whole log is moved")
        let wal = dir.appendingPathComponent("kinolune-core.db-wal")
        let size = (try? FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? Int) ?? 0
        XCTAssertEqual(size, 0, "the log is moved into the file")
        XCTAssertNil(library.takeRepair())
    }
}
