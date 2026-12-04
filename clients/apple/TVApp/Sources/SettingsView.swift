// SPDX-License-Identifier: MPL-2.0
// TV-001: Settings skeleton, a classic tvOS list (01 §2.2) with the "About" facts.
// TV-006: "Storage" section: library size, image cache, Clear Image Cache.
// UI-065: "Sounds" section: the «Interface Sounds» switch.
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var sounds = UISounds.shared

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            PaIcon.settings.image()
                .resizable()
                .frame(width: 240, height: 240)
                .foregroundStyle(Theme.Color.textTertiary)
                .frame(maxWidth: .infinity)
            List {
                Section("About") {
                    row("Core version", BuildInfo.core, id: "settings-core-version")
                    row("Build flavour", BuildInfo.flavor.rawValue, id: "settings-flavor")
                    row("App version", appVersion, id: "settings-app-version")
                }
                // UI-065: soft interface sounds, on by default on TV.
                Section {
                    Toggle("Interface Sounds", isOn: soundsBinding)
                        .accessibilityIdentifier("settings-ui-sounds")
                } header: {
                    Text("Sounds")
                } footer: {
                    Text("Soft sounds when you move around and press the remote. Never during a video.")
                }
                Section("Storage") {
                    row("Library", "\(library.itemCount) items", id: "settings-library-items")
                    row("Database", bytes(library.databaseBytes), id: "settings-database-size")
                    row("Image cache", bytes(library.cacheBytes), id: "settings-cache-size")
                    row("Status", statusText, id: "settings-storage-status")
                    Button("Clear Image Cache") {
                        Task { await library.clearImageCache() }
                    }
                    .disabled(library.status == .restoring || library.status == .opening)
                    .accessibilityIdentifier("settings-clear-cache")
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier(AppTab.settings.screenID)
        }
        .padding(.horizontal, Theme.safeHorizontal)
        .padding(.vertical, Theme.safeVertical)
        .background(Theme.Color.bgBase.ignoresSafeArea())
    }

    /// Turning the sounds on plays the «on» sound so it is heard; off is
    /// silent (the sounds are off already).
    private var soundsBinding: Binding<Bool> {
        Binding(
            get: { sounds.enabled },
            set: { on in
                sounds.enabled = on
                if on { sounds.preview(.toggleOn) }
            }
        )
    }

        private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var statusText: String {
        switch library.status {
        case .opening: "Opening…"
        case .restoring: "Restoring images…"
        case .ready: "Ready"
        case .unavailable: "Unavailable"
        }
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func row(_ title: String, _ value: String, id: String) -> some View {
        // A focusable no-op button so the list rows take focus like system Settings.
        Button {} label: {
            LabeledContent(title, value: value)
        }
        .accessibilityIdentifier(id)
    }
}

#Preview {
    SettingsView()
        .environmentObject(LibraryModel())
}
