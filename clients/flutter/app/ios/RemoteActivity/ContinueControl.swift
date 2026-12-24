// SPDX-License-Identifier: MPL-2.0
// UI-078: a button for Control Center, the Lock Screen and the Action button:
// it resumes the title watched last. Its name comes from the snapshot of the
// widget (UI-040), so App Lock and a PIN hide it, too.
import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct ContinueControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(
      kind: ContinueTitleIntent.controlKind, provider: ContinueControlProvider()
    ) { title in
      ControlWidgetButton(action: ContinueTitleIntent()) {
        Label {
          title.map { Text(verbatim: $0) } ?? Text("Continue Watching")
        } icon: {
          Image(systemName: "play.fill")
        }
      }
    }
    .displayName("Continue Watching")
    .description("Resumes the last title.")
  }
}

/// The name of the title; nil without one, and in the gallery.
@available(iOS 18.0, *)
struct ContinueControlProvider: ControlValueProvider {
  let previewValue: String? = nil

  func currentValue() async throws -> String? {
    ContinueStore.shared()?.read()?.items.first?.title
  }
}
