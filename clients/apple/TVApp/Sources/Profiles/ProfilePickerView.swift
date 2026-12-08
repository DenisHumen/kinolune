// SPDX-License-Identifier: MPL-2.0
// TV-011: «Кто смотрит?» — the profile picker at launch and from Settings,
// on the system focus engine (avatars as focusable cards), and the gate
// that covers the app with the picker or a PIN pad.
import SwiftUI

/// Covers the whole app while a profile is picked or a PIN is asked.
struct ProfileGateView: View {
    @EnvironmentObject private var profiles: ProfileModel
    let gate: ProfileModel.Gate

    var body: some View {
        ZStack {
            Theme.Color.bgBase.ignoresSafeArea()
            switch gate {
            case .picker:
                ProfilePickerView()
            case let .pin(request):
                PinPadView(
                    request: request,
                    error: profiles.pinError,
                    lockedUntil: profiles.lockedUntil,
                    busy: profiles.busy,
                    onSubmit: { pin in Task { await profiles.submit(pin, for: request) } },
                    onCancel: request.cancellable ? { profiles.cancel() } : nil,
                    onLockExpired: { profiles.lockExpired() }
                )
            }
        }
    }
}

struct ProfilePickerView: View {
    @EnvironmentObject private var profiles: ProfileModel
    @FocusState private var focused: Int64?

    var body: some View {
        VStack(spacing: 70) {
            Text("Who's Watching?")
                .font(.title.weight(.semibold))
                .foregroundStyle(Theme.Color.textPrimary)
                .accessibilityIdentifier("profile-picker")
            HStack(spacing: 60) {
                ForEach(profiles.profiles) { profile in
                    ProfileButton(profile: profile, active: profile.id == profiles.active?.id) {
                        Task { await profiles.choose(profile) }
                    }
                    .focused($focused, equals: profile.id)
                }
            }
            .focusSection()
            .defaultFocus($focused, profiles.active?.id)
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                if focused == nil { focused = profiles.active?.id ?? profiles.profiles.first?.id }
            }
        }
        .padding(Theme.safeHorizontal)
        .onExitCommand(perform: cancelAction)
    }

    private var cancelAction: (() -> Void)? {
        if case .picker(cancellable: true) = profiles.gate { return { profiles.cancel() } }
        return nil
    }
}

private struct ProfileButton: View {
    let profile: TVProfile
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 20) {
                ProfileAvatar(profile: profile, size: 200)
                HStack(spacing: 10) {
                    if profile.asksOwnPin {
                        Image(systemName: "lock.fill").font(.callout)
                    }
                    Text(profile.displayName).font(.title3)
                }
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            .padding(24)
        }
        .buttonStyle(.card)
        .accessibilityIdentifier("profile-\(profile.id)")
        .accessibilityLabel(profile.displayName)
    }

    private var caption: String {
        var parts: [String] = []
        if profile.isKid { parts.append("Kid") }
        if let age = profile.maxAge { parts.append("\(age)+") }
        if active { parts.append("Current") }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}

/// A round avatar: the colour of the profile's palette index and its
/// initial (the apps store a palette index or an asset name).
struct ProfileAvatar: View {
    let profile: TVProfile
    var size: CGFloat = 120

    /// Neutral palette; an index out of range wraps, an asset name hashes.
    static let palette: [Color] = [
        PaTokens.accentDefault,
        Color(red: 0.42, green: 0.36, blue: 0.75),
        Color(red: 0.80, green: 0.45, blue: 0.20),
        Color(red: 0.20, green: 0.55, blue: 0.35),
        Color(red: 0.70, green: 0.25, blue: 0.45),
        Color(red: 0.85, green: 0.65, blue: 0.15),
        Color(red: 0.30, green: 0.45, blue: 0.65),
        Color(red: 0.45, green: 0.45, blue: 0.48),
    ]

    static func color(for avatar: String?) -> Color {
        guard let avatar, !avatar.isEmpty else { return palette[0] }
        let index = Int(avatar) ?? avatar.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[((index % palette.count) + palette.count) % palette.count]
    }

    var body: some View {
        Circle()
            .fill(Self.color(for: profile.avatar))
            .overlay {
                Text(String(profile.displayName.prefix(1)).uppercased())
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(PaTokens.textOnAccent)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
