// SPDX-License-Identifier: MPL-2.0
// EXT-005: one screen for the whole wait, or one line about why not.
// Closing it does not stop the device: the film may still come.
import SwiftUI
import WatchRemoteKit

struct StartScreen: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var router: Router
    /// Stays while the screen slides away.
    @State private var shown: WatchStart = .idle

    var body: some View {
        NavigationStack {
            Group {
                switch shown {
                case let .turningOn(device): turningOn(device)
                case let .refused(refusal, device): refused(refusal, device)
                case let .trouble(trouble): StateMessage(trouble) { router.playAgain() }
                case .idle, .started: Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { library.closeStart() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(Text("Close"))
                }
            }
            .containerBackground(for: .navigation) {
                if let model = router.starting, case .turningOn = shown {
                    Art(model.pictured, .wide, tile: .black)
                        .overlay { Shade() }
                        .opacity(0.45)
                        .ignoresSafeArea()
                        .environmentObject(library)
                }
            }
        }
        .onChange(of: library.start, initial: true) { _, start in
            if start != .idle { shown = start }
        }
    }

    private func turningOn(_ device: WatchDevice) -> some View {
        VStack(spacing: 8) {
            ProgressView().frame(height: 30)
            Text("Turning on").font(.headline)
            Text(verbatim: device.name).font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
        }
        .multilineTextAlignment(.center)
        .scenePadding(.horizontal)
        .accessibilityElement(children: .combine)
    }

    /// One button: another device when there is one, unless the answer is to
    /// open the app on this one.
    @ViewBuilder
    private func refused(_ refusal: WatchRefusal, _ device: WatchDevice) -> some View {
        let other = refusal != .openThere && router.starting?.otherDevices == true
        StateMessage(
            icon: device.kind.offIcon, text: Text(verbatim: refusal.text(device.name)),
            button: other ? "Another device" : "Try again"
        ) {
            if other {
                router.otherDevice()
                library.closeStart()
            } else {
                router.playAgain()
            }
        }
    }
}

private extension WatchDevice.Kind {
    var offIcon: String {
        switch self {
        case .phone: "iphone.slash"
        case .tv: "tv.slash"
        case .tablet, .desktop: "exclamationmark.circle"
        }
    }
}
