// SPDX-License-Identifier: MPL-2.0
import Testing
import UIKit

@testable import Runner

/// UI-080: what Dart learns about the fold of an iPhone Duo.
@MainActor
struct DeviceFoldTests {
  @Test func theFoldGoesWithTheSizeOfItsWindow() {
    let payload = DeviceFold.payload(
      fold: CGRect(x: 0, y: 455, width: 669, height: 40),
      in: CGSize(width: 669, height: 951))
    #expect(payload == [0, 455, 669, 495, 669, 951])
  }

  @Test func aFlatDeviceHasNoFold() {
    let size = CGSize(width: 669, height: 951)
    #expect(DeviceFold.payload(fold: nil, in: size) == nil)
    #expect(DeviceFold.payload(fold: .zero, in: size) == nil)
  }

  @Test func theProbeCoversTheViewOnceAndTakesNoTouches() throws {
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
    let fold = DeviceFold()
    fold.watch(view)
    fold.watch(view)
    let probe = try #require(view.subviews.first)
    #expect(view.subviews.count == 1)
    #expect(probe.frame == view.bounds)
    #expect(view.hitTest(CGPoint(x: 100, y: 100), with: nil) === view)
  }

  @Test func theProbeAsksAgainForANewSize() {
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
    let fold = DeviceFold()
    fold.watch(view)
    view.layoutIfNeeded()
    view.updateConstraintsIfNeeded()
    #expect(fold.asked == CGSize(width: 466, height: 678))
    view.frame.size = CGSize(width: 669, height: 951)
    view.layoutIfNeeded()
    view.updateConstraintsIfNeeded()
    #expect(fold.asked == CGSize(width: 669, height: 951))
  }
}
