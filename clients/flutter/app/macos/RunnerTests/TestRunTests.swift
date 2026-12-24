import Cocoa
import FlutterMacOS
import Testing

@testable import Kinolune

/// BUG-284: the tests must not open the data of whoever runs them.
@MainActor
struct TestRunTests {
  @Test func theTestsRunWithoutFlutter() {
    #expect(TestRun.active)
    let windows = NSApp.windows.compactMap { $0 as? MainFlutterWindow }
    #expect(!windows.isEmpty)
    for window in windows {
      #expect(window.contentViewController?.children.contains { $0 is FlutterViewController } != true)
    }
  }

  @Test func anOrdinaryStartIsNotATestRun() {
    #expect(!TestRun.marks(["XCODE_SCHEME_NAME": "Runner", "HOME": "/"]))
  }
}
