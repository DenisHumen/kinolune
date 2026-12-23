// SPDX-License-Identifier: MPL-2.0
// TV-011 (ADR-0059 «PIN-пад»): a 3×4 grid of focusable keys for the Siri
// Remote and remotes without a touch surface: the focus engine moves over
// the keys, Select presses one. No system keyboard. 4–8 digits; OK checks.
// While the wrong-PIN backoff runs the pad shows a countdown and checks
// nothing.
// DSN-030 (v2): glass keys that lift with the focus, dots in the accent.
import SwiftUI

struct PinPadView: View {
    let request: ProfileModel.PinRequest
    let error: String?
    let lockedUntil: Date?
    let busy: Bool
    let onSubmit: (String) -> Void
    var onCancel: (() -> Void)?
    var onLockExpired: () -> Void = {}

    /// PIN length of the core (`PIN_DIGITS`).
    static let minDigits = 4
    static let maxDigits = 8

    /// Key labels row by row; the identifiers of UI tests are `pin-key-<label>`.
    static let rows: [[String]] = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["delete", "0", "ok"]]

    @State private var entered = ""
    @FocusState private var focused: String?

    var body: some View {
        VStack(spacing: 36) {
            VStack(spacing: 12) {
                Text(request.title)
                    .font(.system(size: 48, weight: .bold))
                    .foregroundStyle(V2.palette.text)
                    .accessibilityIdentifier("pin-title")
                if let subtitle = request.subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 900)
                }
            }
            dots
            status.frame(minHeight: 44)
            grid
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pin-pad")
        .onExitCommand(perform: onCancel)
        .defaultFocus($focused, "1")
        // The picker card that had the focus is gone: give it to "1" (the
        // focus engine does not move it on its own after the swap).
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            if focused == nil { focused = "1" }
        }
        .onChange(of: error) { _, new in if new != nil { entered = "" } }
        .onChange(of: request) { _, _ in entered = "" }
    }

    private var dots: some View {
        HStack(spacing: 22) {
            ForEach(0 ..< max(Self.minDigits, entered.count), id: \.self) { i in
                Circle()
                    .fill(i < entered.count ? V2.palette.accent : Color.clear)
                    .overlay(Circle().stroke(i < entered.count ? V2.palette.accent : V2.palette.textMuted, lineWidth: 3))
                    .animation(.easeOut(duration: 0.15), value: entered.count)
                    .frame(width: 28, height: 28)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(entered.count) digits")
        .accessibilityIdentifier("pin-dots")
    }

    @ViewBuilder
    private var status: some View {
        if let lockedUntil, lockedUntil > Date() {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(lockedUntil.timeIntervalSince(context.date).rounded(.up)))
                Text("Too many wrong PINs. Try again in \(left) s.")
                    .font(.callout)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .accessibilityIdentifier("pin-locked")
                    .onChange(of: left) { _, now in if now == 0 { onLockExpired() } }
            }
        } else if let error {
            Text(error)
                .font(.callout.weight(.semibold))
                .foregroundStyle(V2.palette.accent)
                .accessibilityIdentifier("pin-error")
        } else if busy {
            ProgressView()
        }
    }

    private var grid: some View {
        Grid(horizontalSpacing: 24, verticalSpacing: 24) {
            ForEach(Self.rows, id: \.self) { row in
                GridRow {
                    ForEach(row, id: \.self) { key in
                        Button { press(key) } label: { label(for: key) }
                            .buttonStyle(PinKeyStyle(action: key == "ok"))
                            .focused($focused, equals: key)
                            .disabled(key == "ok" && entered.count < Self.minDigits)
                            .accessibilityIdentifier("pin-key-\(key)")
                            .accessibilityLabel(accessibilityLabel(for: key))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func label(for key: String) -> some View {
        Group {
            switch key {
            case "delete": PaIcon.back.image().resizable().frame(width: 40, height: 40)
            case "ok": Text("OK")
            default: Text(key)
            }
        }
        .font(.title2.weight(.medium))
        .frame(width: 150, height: 90)
    }

    private func accessibilityLabel(for key: String) -> String {
        switch key {
        case "delete": String(localized: "Delete")
        case "ok": "OK"
        default: key
        }
    }

    private func press(_ key: String) {
        switch key {
        case "delete":
            if !entered.isEmpty { entered.removeLast() }
        case "ok":
            // While something else is checked the digits stay for the next OK.
            guard entered.count >= Self.minDigits, !busy else { return }
            let pin = entered
            entered = ""
            onSubmit(pin)
        default:
            if entered.count < Self.maxDigits { entered.append(key) }
        }
    }
}

/// A key of the pad: glass at rest; the focus fills it and lifts it, OK
/// is the accent once it can be pressed.
private struct PinKeyStyle: ButtonStyle {
    var action = false

    func makeBody(configuration: Configuration) -> some View {
        PinKeyBody(configuration: configuration, action: action)
    }
}

private struct PinKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let action: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        configuration.label
            .foregroundStyle(focused ? p.focusLabel : (action && enabled ? p.onAccent : p.text))
            .background {
                if focused {
                    shape.fill(p.focusFill)
                } else if action && enabled {
                    shape.fill(p.accent)
                } else {
                    Color.clear.glass(.thin, cornerRadius: 28)
                }
            }
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.96 : (focused ? 1.1 : 1)))
            .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 20, y: 10)
            .animation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.28, dampingFraction: 0.72), value: focused)
    }
}

#Preview {
    PinPadView(
        request: .init(purpose: .settings, title: String(localized: "Enter the parent PIN"), subtitle: nil, cancellable: true),
        error: nil, lockedUntil: nil, busy: false, onSubmit: { _ in }
    )
}
