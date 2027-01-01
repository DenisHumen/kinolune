// SPDX-License-Identifier: MPL-2.0
// Settings, a classic tvOS list (01 §2.2): rows on the right; on the left who
// is watching and what this Apple TV holds, and under it the words about the row in focus (BUG-241).
// Settings of a supervised profile are a parent-PIN pad until the PIN is
// entered (TV-011, ADR-0059).
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var profiles: ProfileModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var account: AccountModel
    @EnvironmentObject private var away: HomeAway
    @Environment(\.entitlements) private var entitlements
    @ObservedObject private var sounds = UISounds.shared
    @AppStorage(MusicPlayer.lyricsOnlineKey) private var lyricsOnline = true
    @AppStorage(RemoteLink.allowedKey) private var remoteAllowed = true
    @AppStorage(PlayerBackends.ownEngineKey) private var ownEngine = false
    @FocusState private var focus: SettingsHelp?

    var body: some View {
        HStack(alignment: .top, spacing: 160) {
            VStack(alignment: .leading, spacing: 48) {
                summary
                explanation
            }
            .frame(width: 640, alignment: .topLeading)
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
                .matte()
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier(profiles.settingsLocked ? "settings-locked" : "settings-pin")
            } else {
                list
            }
        }
        .padding(.vertical, Theme.safeVertical)
        .v2Background()
        // BUG-090: the sizes as they are now, not as they were at launch.
        .task { await library.refreshNumbers() }
        // Another tab: the parent token ends (opening Status keeps it).
        .onDisappear {
            if router.selection != .settings { profiles.lockSettings() }
        }
    }

    /// Rows only: what a row does is told on the left while it has the focus.
    private var list: some View {
        List {
            Section("Profile") {
                row(String(localized: "Profile"), profiles.active?.displayName ?? "—", id: "settings-profile")
                if profiles.profiles.count > 1 {
                    Button("Switch Profile") { profiles.showPicker() }
                        .accessibilityIdentifier("settings-switch-profile")
                    Toggle("Ask Who's Watching at Launch", isOn: $profiles.pickerAtLaunch)
                        .accessibilityIdentifier("settings-picker-at-launch")
                }
                if profiles.hasParentPin {
                    Toggle("App Lock", isOn: appLockBinding)
                        .accessibilityIdentifier("settings-app-lock")
                        .explained(.appLock, $focus)
                } else {
                    // Not a disabled switch: the focus would skip it and
                    // nobody would learn what is missing.
                    row(String(localized: "App Lock"), String(localized: "Off"), id: "settings-app-lock")
                        .explained(.appLockNeedsPin, $focus)
                }
            }
            // TV-008 (partly), TV-009: the sources of the library and the
            // passwords this Apple TV needs for them.
            Section("Library") {
                Button("Sources") { router.open(.sources, in: .settings) }
                    .accessibilityIdentifier("settings-sources")
                    .explained(.sources, $focus)
            }
            AppearanceSection(browse: browse, settings: browse.settings, sounds: soundsBinding, focus: $focus)
            Section("Playback") {
                // PLAY-APL-005: off until it was checked on real devices.
                Toggle("Kinolune engine", isOn: $ownEngine)
                    .accessibilityIdentifier("settings-own-engine")
                    .explained(.ownEngine, $focus)
                // UI-050: the phones of this profile as a remote.
                Toggle("Control from a phone", isOn: $remoteAllowed)
                    .accessibilityIdentifier("settings-remote-allowed")
                    .explained(.remote, $focus)
                // TV-013: what leaves the device for lyrics, and its switch.
                Toggle("Look up lyrics online", isOn: $lyricsOnline)
                    .accessibilityIdentifier("settings-lyrics-online")
                    .explained(.lyrics, $focus)
            }
            plusSection
            Section("About") {
                Button {
                    Task { await library.clearImageCache() }
                } label: {
                    LabeledContent("Clear Image Cache", value: cacheText)
                }
                .disabled(library.status == .restoring || library.status == .opening)
                .accessibilityIdentifier("settings-clear-cache")
                // BUG-734: App Store 5.1.1(i); the notices of LGPL and TMDB.
                Button("Privacy Policy") { router.open(.privacy, in: .settings) }
                    .accessibilityIdentifier("settings-privacy")
                Button("Licences") { router.open(.licences, in: .settings) }
                    .accessibilityIdentifier("settings-licences")
                // The versions of the core and the build are there. The last
                // row: UI tests go down to it.
                Button {
                    router.open(.status, in: .settings)
                } label: {
                    LabeledContent("Status", value: Self.appVersion)
                }
                .accessibilityIdentifier("settings-status")
                .explained(.status, $focus)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(AppTab.settings.screenID)
    }

    /// TV-011, ADR-0136: what needs our backend reads Entitlements. BUG-734:
    /// only what this account has: nothing is sold on the TV, so a row
    /// «Needs Kinolune+» led nowhere.
    @ViewBuilder
    private var plusSection: some View {
        let rows = PlusSettings.shown(in: entitlements)
        if account.phase != .unavailable || !rows.isEmpty {
            Section("Kinolune+") {
                // SYNC-023: builds with an account backend only.
                if account.phase != .unavailable {
                    Button {
                        router.open(.account, in: .settings)
                    } label: {
                        LabeledContent("Account", value: accountText)
                    }
                    .accessibilityIdentifier("settings-account")
                    .explained(.plus, $focus)
                }
                ForEach(rows) { plus in
                    row(
                        plus.title,
                        PlusSettings.state(of: plus.feature, in: entitlements, blocked: away.blocked),
                        id: "settings-plus-\(plus.id)"
                    )
                    .explained(.plus, $focus)
                }
            }
        }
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
                        .font(.system(size: 48, weight: .semibold))
                        .foregroundStyle(V2.palette.text)
                        .lineLimit(1)
                    if profiles.active?.isKid == true {
                        Text("Kid profile")
                            .font(.system(size: 25))
                            .foregroundStyle(V2.palette.accent2)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(libraryText)
                Text("\(bytes(library.databaseBytes + library.cacheBytes)) on this Apple TV")
            }
            .font(.system(size: 25))
            .foregroundStyle(V2.palette.accent2)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-summary")
    }

    /// Like the system's Settings: the words about the row in focus. VoiceOver
    /// has them as the hint of the row.
    private var explanation: some View {
        Text(focus?.text ?? "")
            .font(.system(size: 29))
            .foregroundStyle(V2.palette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.2), value: focus)
            .accessibilityHidden(true)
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

    private var cacheText: String {
        switch library.status {
        case .opening: String(localized: "Opening…")
        case .restoring: String(localized: "Restoring images…")
        case .ready: bytes(library.cacheBytes)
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

/// What a row of Settings does, shown while it has the focus.
enum SettingsHelp: Hashable, CaseIterable {
    case appLock, appLockNeedsPin, sources, dimWatched, watchedLast, sounds, ownEngine, remote, lyrics, plus, status

    var text: String {
        switch self {
        case .appLock: String(localized: "App Lock asks a PIN when Kinolune opens and when you come back to it.")
        case .appLockNeedsPin: String(localized: "Set a parent PIN in Kinolune on a phone or a computer first.")
        case .sources: String(localized: "Connections and passwords")
        case .dimWatched: String(localized: "Watched titles look a little greyer until selected.")
        case .watchedLast: String(localized: "Watched titles come after the rest in Movies and TV Shows.")
        case .sounds: String(localized: "Soft sounds when you move around and press the remote. Never during a video.")
        case .ownEngine: String(localized: "Plays films with the decoders of Apple TV: HDR, Match Content and Dolby Atmos. Files it cannot open play as before.")
        case .remote: String(localized: "While a video plays here, the phones of this profile show a remote for it.")
        case .lyrics: String(localized: "Sends the artist, title, album and length of the track to LRCLIB.")
        case .plus: String(localized: "Everything on this TV works without a subscription. These need Kinolune servers.")
        case .status: String(localized: "Library, sources, versions")
        }
    }
}

private extension View {
    /// The row's words: on the left with the focus, as a hint for VoiceOver.
    func explained(_ help: SettingsHelp, _ focus: FocusState<SettingsHelp?>.Binding) -> some View {
        focused(focus, equals: help).accessibilityHint(help.text)
    }
}

/// TV-020: how watched titles look and where they are listed. UI-065: soft
/// interface sounds, on by default on TV.
private struct AppearanceSection: View {
    let browse: BrowseModel
    @ObservedObject var settings: ViewSettings
    let sounds: Binding<Bool>
    let focus: FocusState<SettingsHelp?>.Binding

    var body: some View {
        Section("Appearance") {
            Toggle("Dim Watched", isOn: Binding(
                get: { settings.dimWatched },
                set: { on in Task { await browse.setDimWatched(on) } }
            ))
            .accessibilityIdentifier("settings-dim-watched")
            .explained(.dimWatched, focus)
            Toggle("Watched at the End", isOn: Binding(
                get: { settings.watchedLast },
                set: { on in Task { await browse.setWatchedLast(on) } }
            ))
            .accessibilityIdentifier("settings-watched-last")
            .explained(.watchedLast, focus)
            Toggle("Interface Sounds", isOn: sounds)
                .accessibilityIdentifier("settings-ui-sounds")
                .explained(.sounds, focus)
        }
    }
}

#Preview {
    SettingsView()
        .environmentObject(LibraryModel())
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(ProfileModel())
        .environmentObject(AccountModel())
        .environmentObject(HomeAway(account: AccountModel()))
        .environmentObject(AppRouter())
}
