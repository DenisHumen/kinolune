// SPDX-License-Identifier: MPL-2.0
import Cocoa
import FlutterMacOS
import Foundation
import Testing

@testable import Kinolune

/// UI-078: the snapshot of the desktop widget. The rules of the files are
/// tested on iOS (ContinueWidgetTests); here is what differs on a Mac.
struct ContinueStoreTests {
  @Test func theAppWritesIntoItsOwnFolder() throws {
    let store = try #require(ContinueStore.shared())
    // The folder of the widget's entitlement.
    #expect(store.directory.path.hasSuffix("/Application Support/app.kinolune/ContinueWidget"))
  }

  @MainActor @Test func aPosterBecomesAJPEG() async throws {
    let store = ContinueStore(
      directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("continue-\(UUID().uuidString)"))
    var reloads = 0
    let bridge = ContinueWidgetBridge(store: store, reload: { reloads += 1 })
    let bitmap = try #require(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 30, bitsPerSample: 8,
        samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let args: [String: Any] = [
      "items": [["id": "m1", "title": "One", "percent": 40, "poster": "pa"]],
      "posters": ["pa": FlutterStandardTypedData(bytes: png)],
    ]
    let missing: Any? = await withCheckedContinuation { done in
      bridge.handle(FlutterMethodCall(methodName: "publish", arguments: args)) {
        nonisolated(unsafe) let answer = $0
        done.resume(returning: answer)
      }
    }
    #expect(missing as? [String] == [])
    #expect(store.read()?.items.map(\.title) == ["One"])
    #expect(try Data(contentsOf: store.poster("pa")).starts(with: [0xFF, 0xD8]))
    #expect(reloads == 1)
    #expect(try store.clear())
  }
}
