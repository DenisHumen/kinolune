// SPDX-License-Identifier: MPL-2.0
// TV-009, TV-008: «Введите пароль для источника …». A library copied or
// synced from another device keeps its sources but not their passwords
// (they stay in that device's keychain); the TV asks once, with the tvOS
// keyboard (Siri Remote, a remote without a touchpad, or the Apple TV
// Remote / keyboard on a phone), and the core keeps the password in the
// Keychain (`set_source_password`). The text is never logged or shown.
import SwiftUI

struct SourcePasswordSheet: View {
    let sourceName: String
    let username: String?
    /// The password just entered was refused.
    var refused = false
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var password = ""
    @FocusState private var field: Bool
    private let palette = RedesignPalette.current

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 18) {
                PaIcon.networkShare.image()
                    .resizable()
                    .frame(width: 48, height: 48)
                    .foregroundStyle(palette.accent)
                Text("Enter the password for «\(sourceName)»")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(palette.text)
                    .accessibilityIdentifier("source-password-title")
            }
            Text(refused
                ? "The source did not accept this password. Try again."
                : "This library came from another device. Its passwords stay there, so Apple TV asks once and keeps the password in its Keychain.")
                .font(.system(size: 26))
                .foregroundStyle(refused ? palette.accent : palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(refused ? "source-password-refused" : "source-password-note")
            if let username, !username.isEmpty {
                Text("User: \(username)")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(palette.text)
            }
            SecureField("Password", text: $password)
                .focused($field)
                .submitLabel(.done)
                .onSubmit(submit)
                .accessibilityIdentifier("source-password-field")
            HStack(spacing: 24) {
                Button("Save", action: submit)
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .disabled(password.isEmpty)
                    .accessibilityIdentifier("source-password-save")
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("source-password-cancel")
            }
        }
        .padding(56)
        .frame(width: 1200, alignment: .leading)
        .glass(.thick, cornerRadius: 48)
        .onAppear { field = true }
        .onExitCommand(perform: onCancel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("source-password")
    }

    private func submit() {
        guard !password.isEmpty else { return }
        let typed = password
        password = ""
        onSubmit(typed)
    }
}
