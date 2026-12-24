// SPDX-License-Identifier: MPL-2.0
// UI-078: «Continue Watching» on the desktop of a Mac and in Notification
// Center. The widget itself is the one of the iPhone (ios/RemoteActivity).
import SwiftUI
import WidgetKit

@main
struct ContinueWidgetBundle: WidgetBundle {
  var body: some Widget {
    ContinueWidget()
  }
}
