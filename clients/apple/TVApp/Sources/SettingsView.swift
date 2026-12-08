// SPDX-License-Identifier: MPL-2.0
// TV-001: Settings skeleton, a classic tvOS list (01 §2.2) with the "About" facts.
// TV-006: "Storage" section: library size, image cache, Clear Image Cache.
// TV-007: the library count is the core's library (BrowseModel).
// UI-065: "Sounds" section: the «Interface Sounds» switch.
// TV-011: "Profile" section (switch profile, picker at launch, App Lock),
// "Kinolune+" rows read through Entitlements, «Состояние» (Status). Settings
// of a supervised profile are a parent-PIN pad until the PIN is entered
// (ADR-0059).
// TV-008/TV-009: "Library" → Sources.
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var profiles: ProfileModel
    @EnvironmentObject private var router: AppRouter
    @Environment(\.entitlements) private var entitlements
    @ObservedObject private var sounds = UISounds.shared

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            PaIcon.settings.image()
                .resizable()
                .frame(width: 240, height: 240)
                .foregroundStyle(Theme.Color.textTertiary)
                .frame(maxWidth: .infinity)
            if let pad = profiles.settingsPad {
                PinPadView(
                    request: pad,
                    error: profiles.pinError,
                    lockedUntil: profiles.lockedUntil,
                    busy: profiles.busy,
                    onSubmit: { pin in Task { await profiles.submit(pin, for: pad) } },
                    onCancel: pad.cancellable ? { profiles.cancelSettingsRequest() } : nil,
                    onLockExpired: { profiles.lockExpired() }
                )
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier(profiles.settingsLocked ? "settings-locked" : "settings-pin")
            } else {
                list
            }
        }
        .padding(.horizontal, Theme.safeHorizontal)
        .padding(.vertical, Theme.safeVertical)
        .background(Theme.Color.bgBase.ignoresSafeArea())
        // Another tab: the parent token ends (opening Status keeps it).
        .onDisappear {
            if router.selection != .settings { profiles.lockSettings() }
        }
    }

    private var list: some View {
        List {
            Section {
                row("Profile", profiles.active?.displayName ?? "—", id: "settings-profile")
                if profiles.profiles.count > 1 {
                    Button("Switch Profile") { profiles.showPicker() }
                        .accessibilityIdentifier("settings-switch-profile")
                    Toggle("Ask Who's Watching at Launch", isOn: $profiles.pickerAtLaunch)
                        .accessibilityIdentifier("settings-picker-at-launch")
                }
                Toggle("App Lock", isOn: appLockBinding)
                    .disabled(!profiles.hasParentPin)
                    .accessibilityIdentifier("settings-app-lock")
            } header: {
                Text("Profile")
            } footer: {
                Text(profiles.hasParentPin
                    ? "App Lock asks a PIN when Kinolune opens and when you come back to it."
                    : "App Lock and parental control need a parent PIN. Set one in Kinolune on a phone or a computer.")
            }
            Section("About") {
                row("Core version", BuildInfo.core, id: "settings-core-version")
                row("Build flavour", BuildInfo.flavor.rawValue, id: "settings-flavor")
                row("App version", Self.appVersion, id: "settings-app-version")
                Button {
                    router.open(.status, in: .settings)
                } label: {
                    LabeledContent("Status", value: "Library, sources, versions")
                }
                .accessibilityIdentifier("settings-status")
            }
            // TV-008 (partly), TV-009: the sources of the library and the
            // passwords this Apple TV needs for them.
            Section {
                Button {
                    router.open(.sources, in: .settings)
                } label: {
                    LabeledContent("Sources", value: "Connections and passwords")
                }
                .accessibilityIdentifier("settings-sources")
            } header: {
                Text("Library")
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
            // TV-011, ADR-0136: what needs our backend reads Entitlements.
            Section {
                ForEach(PlusSettings.rows) { plus in
                    row(plus.title, PlusSettings.state(of: plus.feature, in: entitlements), id: "settings-plus-\(plus.id)")
                }
            } header: {
                Text("Kinolune+")
            } footer: {
                Text("Everything on this TV works without a subscription. These need Kinolune servers.")
            }
            Section("Storage") {
                // TV-007: the core's library (kinolune-core.db) that Home and
                // the grids show.
                row("Library", libraryText, id: "settings-library-items")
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

    private var appLockBinding: Binding<Bool> {
        Binding(
            get: { profiles.appLockEnabled },
            set: { profiles.setAppLock($0) }
        )
    }

    private var libraryText: String {
        let movies = browse.movies.count
        let shows = browse.shows.count
        return "\(movies) " + (movies == 1 ? "movie" : "movies") + " · \(shows) " + (shows == 1 ? "show" : "shows")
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

    /// "0.1.0 (1)".
    static var appVersion: String {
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
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(ProfileModel())
        .environmentObject(AppRouter())
}
