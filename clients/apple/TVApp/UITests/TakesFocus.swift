// SPDX-License-Identifier: MPL-2.0
import XCTest

extension XCUIElement {
    /// Whether the element gets the focus within `timeout`: on a slow machine
    /// it moves a moment after the press, and a press during the move is lost.
    func takesFocus(timeout: TimeInterval = 5) -> Bool {
        let end = Date(timeIntervalSinceNow: timeout)
        repeat {
            if exists, hasFocus { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        return false
    }
}
