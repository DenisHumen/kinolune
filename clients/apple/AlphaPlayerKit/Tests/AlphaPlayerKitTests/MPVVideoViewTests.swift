// SPDX-License-Identifier: MPL-2.0
// BUG-214: libmpv draws only into a layer that has a drawable size.

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
@testable import AlphaPlayerKit
import XCTest

@MainActor
final class MPVVideoViewTests: XCTestCase {
    func testLayerHasASizeBeforeTheViewDoes() {
        let size = MPVVideoView(frame: .zero).metalLayer.drawableSize
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertGreaterThan(size.height, 0)
    }

    func testLayerFollowsTheView() {
        let view = MPVVideoView(frame: .zero)
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        XCTAssertEqual(view.metalLayer.drawableSize, CGSize(width: 640, height: 360))
        view.setFrameSize(NSSize(width: 320, height: 200))
        XCTAssertEqual(view.metalLayer.drawableSize, CGSize(width: 320, height: 200))
    }

    func testLayerHasThePixelsOfTheScreen() {
        let view = MPVVideoView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView?.addSubview(view)
        let scale = window.backingScaleFactor
        XCTAssertEqual(view.metalLayer.contentsScale, scale)
        XCTAssertEqual(view.metalLayer.drawableSize, CGSize(width: 640 * scale, height: 360 * scale))
    }

    /// PLAY-DSK-003: libmpv asks for it from a thread of its own, and only the
    /// main thread makes the display brighter.
    func testLayerTurnsHDROnFromTheMainThread() async {
        let layer = MPVVideoView(frame: .zero).metalLayer
        let asked = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            layer.wantsExtendedDynamicRangeContent = true
            asked.signal()
        }
        XCTAssertEqual(waitHere(asked), .success)
        XCTAssertFalse(layer.wantsExtendedDynamicRangeContent)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertTrue(layer.wantsExtendedDynamicRangeContent)
    }

    /// Not in an async function: the main thread is to stand still.
    private func waitHere(_ semaphore: DispatchSemaphore) -> DispatchTimeoutResult {
        semaphore.wait(timeout: .now() + 5)
    }
}
#elseif canImport(UIKit)
@testable import AlphaPlayerKit
import UIKit
import XCTest

@MainActor
final class MPVVideoViewTests: XCTestCase {
    func testLayerHasASizeBeforeTheViewDoes() {
        let size = MPVVideoView(frame: .zero).metalLayer.drawableSize
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertGreaterThan(size.height, 0)
    }

    func testLayerHasThePixelsOfTheScreen() {
        let scale = UIScreen.main.nativeScale
        let view = MPVVideoView(frame: .zero)
        for size in [CGSize(width: 640, height: 360), CGSize(width: 320, height: 200)] {
            view.frame = CGRect(origin: .zero, size: size)
            view.layoutIfNeeded()
            XCTAssertEqual(view.metalLayer.drawableSize, CGSize(width: size.width * scale, height: size.height * scale))
        }
    }
}
#endif
