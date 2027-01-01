// SPDX-License-Identifier: MPL-2.0
import Flutter
import Testing
import UIKit

@testable import Runner

/// BUG-730: the AirPlay half of an iPhone, as far as it goes without a TV.
@MainActor
struct AirPlayBridgeTests {
  private func ask(_ bridge: AirPlayBridge, _ method: String, _ args: [String: Any]? = nil) -> Any? {
    var answer: Any?
    bridge.handle(FlutterMethodCall(methodName: method, arguments: args)) { answer = $0 }
    return answer
  }

  @Test func answersTheChannelOfTheMac() {
    let bridge = AirPlayBridge()
    #expect(ask(bridge, "available") as? Bool == true)
    #expect(ask(bridge, "status") == nil)
    #expect(ask(bridge, "connect") as? NSObject === FlutterMethodNotImplemented)
  }

  @Test(arguments: ["", "/films/a.mp4", "file:///films/a.mp4"])
  func aTvCannotOpenAFileOfThePhone(url: String) {
    #expect(ask(AirPlayBridge(), "airPlay", ["url": url]) as? Bool == false)
  }

  @Test func thePickerStandsAtTheButton() {
    #expect(
      AirPlayBridge.anchor(["x": 10.0, "y": 20.0, "width": 40.0, "height": 44.0])
        == CGRect(x: 10, y: 20, width: 40, height: 44))
    // From the «•••» menu there is no button.
    #expect(
      AirPlayBridge.anchor(["x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0])
        == CGRect(x: 0, y: 0, width: 1, height: 1))
  }

  @Test func onlyAPauseOfTheUserStays() {
    #expect(AirPlayBridge.goesOn(interrupted: false, sinceStart: 1))
    #expect(AirPlayBridge.goesOn(interrupted: true, sinceStart: 600))
    #expect(!AirPlayBridge.goesOn(interrupted: false, sinceStart: 600))
  }
}
