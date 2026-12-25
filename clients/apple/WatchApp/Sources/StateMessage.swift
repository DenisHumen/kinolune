// SPDX-License-Identifier: MPL-2.0
// EXT-005: one short line instead of a page, and one button that helps.
import SwiftUI
import WatchRemoteKit

struct StateMessage: View {
    let icon: String
    let text: Text
    var detail: LocalizedStringKey?
    var button: LocalizedStringKey?
    var action: () -> Void = {}

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.frame(maxHeight: .infinity)
            ScrollView { content }
        }
        .scenePadding(.horizontal)
    }

    private var content: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(WatchPalette.current.muted)
                .accessibilityHidden(true)
            text.font(.headline).fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(WatchPalette.current.muted)
            }
            if let button {
                Button(button, action: action)
                    .buttonStyle(SoftButtonStyle())
                    .mainAction()
                    .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

extension StateMessage {
    /// The iPhone does not give the library.
    init(_ trouble: WatchTrouble, retry: @escaping () -> Void) {
        switch trouble {
        case .phoneAway:
            self.init(icon: "iphone.slash", text: Text("iPhone is not nearby"), button: "Try again", action: retry)
        case .openPhone:
            self.init(icon: "iphone", text: Text("Open Kinolune on iPhone"), button: "Try again", action: retry)
        case .updatePhone:
            self.init(
                icon: "arrow.down.circle", text: Text("Update Kinolune on iPhone"), button: "Try again",
                action: retry)
        case .locked:
            // Opens by itself: the iPhone tells when it is unlocked.
            self.init(icon: "lock", text: Text("Open Kinolune on iPhone"), detail: "The library is locked")
        }
    }
}
