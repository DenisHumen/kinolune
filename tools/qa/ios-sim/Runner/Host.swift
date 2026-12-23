// SPDX-License-Identifier: MPL-2.0
import SwiftUI

/// XCUITest needs an application of its own; nothing happens in it.
@main
struct KsimHost: App {
    var body: some Scene { WindowGroup { Color.black } }
}
