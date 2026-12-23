// SPDX-License-Identifier: MPL-2.0
// TV-001: Settings skeleton, a classic tvOS list (01 §2.2) with the "About" facts.
// TV-006: "Storage" section: library size, image cache, Clear Image Cache.
// TV-007: the library count is the core's library (BrowseModel).
// UI-065: "Sounds" section: the «Interface Sounds» switch.
// TV-011: String(localized: "Profile") section (switch profile, picker at launch, App Lock),
// "Kinolune+" rows read through Entitlements, «Состояние» (Status). Settings
// of a supervised profile are a parent-PIN pad until the PIN is entered
// (ADR-0059).
// TV-008/TV-009: "Library" → Sources.
// DSN-030 (v2): ambient background; on the left a glass plaque with who is
// watching and what this Apple TV holds instead of a big grey icon; the
// list keeps the system rows (focus, toggles) over the ambient light.
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var profiles: ProfileModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var account: AccountModel
    @Environment(\.entitlements) private var entitlements
    @ObservedObject private var sounds = UISounds.shared
    @AppStorage(MusicPlayer.lyricsOnlineKey) private var lyricsOnline = true
    @AppStorage(RemoteLink.allowedKey) private var remoteAllowed = true
    @AppStorage(PlayerBackends.ownEngineKey) private var ownEngine = false

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            summary
                .frame(maxWidth: .infinity, alignment: .top)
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
                .padding(.horizontal, 60)
                .padding(.vertical, 44)
                .glass(.regular, cornerRadius: V2.panelRadius)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier(profiles.settingsLocked ? "settings-locked" : "settings-pin")
            } else {
                list
            }
        }
        .padding(.horizontal, Theme.safeHorizontal)
        .padding(.vertical, Theme.safeVertical)
        .v2Background()
        // BUG-090: the sizes as they are now, not as they were at launch.
        .task { await library.refreshNumbers() }
        // Another tab: the parent token ends (opening Status keeps it).
        .onDisappear {
            if router.selection != .settings { profiles.lockSettings() }
        }
    }

    private var list: some View {
        List {
            Section {
                row(String(localized: "Profile"), profiles.active?.displayName ?? "—", id: "settings-profile")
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
                    ? String(localized: "App Lock asks a PIN when Kinolune opens and when you come back to it.")
                    : String(localized: "App Lock and parental control need a parent PIN. Set one in Kinolune on a phone or a computer."))
            }
            Section("About") {
                row(String(localized: "Core version"), BuildInfo.core, id: "settings-core-version")
                row(String(localized: "Build flavour"), BuildInfo.flavor.rawValue, id: "settings-flavor")
                row(String(localized: "App version"), Self.appVersion, id: "settings-app-version")
                Button {
                    router.open(.status, in: .settings)
                } label: {
                    LabeledContent("Status", value: String(localized: "Library, sources, versions"))
                }
                .accessibilityIdentifier("settings-status")
            }
            // TV-008 (partly), TV-009: the sources of the library and the
            // passwords this Apple TV needs for them.
            Section {
                Button {
                    router.open(.sources, in: .settings)
                } label: {
                    LabeledContent("Sources", value: String(localized: "Connections and passwords"))
                }
                .accessibilityIdentifier("settings-sources")
            } header: {
                Text("Library")
            }
            AppearanceSection(browse: browse, settings: browse.settings)
            // PLAY-APL-005: off until it was checked on real devices.
            Section {
                Toggle("Kinolune engine (beta)", isOn: $ownEngine)
                    .accessibilityIdentifier("settings-own-engine")
            } header: {
                Text("Playback")
            } footer: {
                Text("Plays films with the decoders of Apple TV: HDR, Match Content and Dolby Atmos. Files it cannot open play as before.")
            }
            // UI-050: the phones of this profile as a remote.
            Section {
                Toggle("Control from a phone", isOn: $remoteAllowed)
                    .accessibilityIdentifier("settings-remote-allowed")
            } footer: {
                Text("While a video plays here, the phones of this profile show a remote for it.")
            }
            // TV-013: what leaves the device for lyrics, and its switch.
            Section {
                Toggle("Look up lyrics online", isOn: $lyricsOnline)
                    .accessibilityIdentifier("settings-lyrics-online")
            } header: {
                Text("Music")
            } footer: {
                Text("Lyrics the files do not have are looked up on LRCLIB: the artist, title, album and length of the track are sent.")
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
                // SYNC-023: builds with an account backend only.
                if account.phase != .unavailable {
                    Button {
                        router.open(.account, in: .settings)
                    } label: {
                        LabeledContent("Account", value: accountText)
                    }
                    .accessibilityIdentifier("settings-account")
                }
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
                row(String(localized: "Library"), libraryText, id: "settings-library-items")
                row(String(localized: "Database"), bytes(library.databaseBytes), id: "settings-database-size")
                row(String(localized: "Image cache"), bytes(library.cacheBytes), id: "settings-cache-size")
                row(String(localized: "Status"), statusText, id: "settings-storage-status")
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

    /// Who is watching and what this Apple TV holds, at a glance.
    private var summary: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 28) {
                if let active = profiles.active {
                    ProfileAvatar(profile: active, size: 120)
                } else {
                    PaIcon.settings.image()
                        .resizable()
                        .frame(width: 100, height: 100)
                        .foregroundStyle(V2.palette.textFaint)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(profiles.active?.displayName ?? String(localized: "Settings"))
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(V2.palette.text)
                        .lineLimit(1)
                    Text(profiles.active?.isKid == true ? String(localized: "Kid profile") : String(localized: "Profile"))
                        .font(.callout)
                        .foregroundStyle(V2.palette.accent2)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                fact(.library, libraryText)
                fact(.hardDrive, String(localized: "\(bytes(library.databaseBytes + library.cacheBytes)) on this Apple TV"))
                fact(.info, "Kinolune " + Self.appVersion)
            }
        }
        .padding(48)
        .frame(maxWidth: 640, alignment: .leading)
        .glass(.regular, cornerRadius: V2.panelRadius)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-summary")
    }

    private func fact(_ icon: PaIcon, _ text: String) -> some View {
        HStack(spacing: 16) {
            icon.image()
                .resizable()
                .frame(width: 30, height: 30)
                .foregroundStyle(V2.palette.textMuted)
            Text(text)
                .font(.callout)
                .foregroundStyle(V2.palette.text.opacity(0.85))
                .lineLimit(1)
        }
    }

    private var accountText: String {
        guard account.phase == .signedIn else { return String(localized: "Not signed in") }
        return account.account?.email ?? String(localized: "Signed in")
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
        return String(localized: "\(movies) movies") + " · " + String(localized: "\(shows) shows")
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
        case .opening: String(localized: "Opening…")
        case .restoring: String(localized: "Restoring images…")
        case .ready: String(localized: "Ready")
        case .unavailable: String(localized: "Unavailable")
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

/// TV-020: how watched titles look and where they are listed.
private struct AppearanceSection: View {
    let browse: BrowseModel
    @ObservedObject var settings: ViewSettings

    var body: some View {
        Section {
            Toggle("Dim Watched", isOn: Binding(
                get: { settings.dimWatched },
                set: { on in Task { await browse.setDimWatched(on) } }
            ))
            .accessibilityIdentifier("settings-dim-watched")
            Toggle("Watched at the End", isOn: Binding(
                get: { settings.watchedLast },
                set: { on in Task { await browse.setWatchedLast(on) } }
            ))
            .accessibilityIdentifier("settings-watched-last")
        } header: {
            Text("Appearance")
        } footer: {
            Text("Watched titles look a little greyer until selected. At the end, they come after the rest in Movies and TV Shows; Continue Watching stays as it is.")
        }
    }
}

#Preview {
    SettingsView()
        .environmentObject(LibraryModel())
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(ProfileModel())
        .environmentObject(AccountModel())
        .environmentObject(AppRouter())
}
