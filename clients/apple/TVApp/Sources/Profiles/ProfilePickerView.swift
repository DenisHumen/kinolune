// SPDX-License-Identifier: MPL-2.0
// TV-011: «Кто смотрит?» — the profile picker at launch and from Settings,
// on the system focus engine (avatars as focusable cards), and the gate
// that covers the app with the picker or a PIN pad.
// DSN-030 (v2): ambient background, matte avatars, names under them; the PIN pad on a glass panel.
import SwiftUI

/// Covers the whole app while a profile is picked or a PIN is asked.
struct ProfileGateView: View {
    @EnvironmentObject private var profiles: ProfileModel
    let gate: ProfileModel.Gate

    var body: some View {
        ZStack {
            AmbientBackground()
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
                .padding(.horizontal, 80)
                .padding(.vertical, 50)
                .glass()
            }
        }
    }
}

struct ProfilePickerView: View {
    @EnvironmentObject private var profiles: ProfileModel
    @FocusState private var focused: Int64?

    var body: some View {
        VStack(spacing: 92) {
            Text("Who's Watching?")
                .font(.system(size: 57, weight: .semibold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier("profile-picker")
            HStack(alignment: .top, spacing: 64) {
                ForEach(profiles.profiles) { profile in
                    ProfileButton(profile: profile, active: profile.id == profiles.active?.id, focus: $focused) {
                        Task { await profiles.choose(profile) }
                    }
                }
            }
            .focusSection()
            .defaultFocus($focused, profiles.active?.id)
            // The library of the profile is being read (BUG-261).
            .overlay(alignment: .bottom) {
                if profiles.busy { ProgressView().offset(y: 90) }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                if focused == nil { focused = profiles.active?.id ?? profiles.profiles.first?.id }
            }
        }
        // The question stands at 220 points from the top of the screen.
        .padding(.top, 220 - Theme.safeVertical)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
    /// The picker's focus: bound on the button itself (the captions under
    /// it are not focusable).
    var focus: FocusState<Int64?>.Binding
    let action: () -> Void

    private var focused: Bool { focus.wrappedValue == profile.id }

    var body: some View {
        VStack(spacing: 26) {
            Button(action: action) {
                ProfileAvatar(profile: profile, size: 240)
                    .overlay {
                        Circle().fill(.black.opacity(CardLight.veil(CardLight.neighbour, focused: focused)))
                    }
            }
            .buttonStyle(LampCardStyle.round(size: 240))
            .focused(focus, equals: profile.id)
            .accessibilityIdentifier("profile-\(profile.id)")
            .accessibilityLabel(profile.displayName)
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    if profile.asksOwnPin {
                        PaIcon.lock.image()
                            .resizable()
                            .frame(width: 26, height: 26)
                    }
                    Text(profile.displayName)
                        .font(.system(size: 38, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(focused ? V2.palette.text : V2.palette.accent2)
                Text(caption)
                    .font(.system(size: 25))
                    .foregroundStyle(V2.palette.accent2)
            }
            .offset(y: focused ? 14 : 0)
            .animation(.easeOut(duration: 0.2), value: focused)
            .accessibilityHidden(true)
        }
        .frame(width: 240)
    }

    private var caption: String {
        var parts: [String] = []
        if profile.isKid { parts.append(String(localized: "Kid")) }
        if let age = profile.maxAge { parts.append("\(age)+") }
        if active { parts.append(String(localized: "Current")) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}

/// A round avatar: the photo of the profile, else its initial on a matte
/// disc. White is the focus only, so a face at rest is never white (DSN-055).
struct ProfileAvatar: View {
    let profile: TVProfile
    var size: CGFloat = 120

    /// The picture of an avatar (BUG-133): the phone app stores
    /// `twitch:<id>;color:<n>;<https URL>` for the photo of a Twitch
    /// account, `color:<n>` for a plain one.
    static func picture(for avatar: String?) -> URL? {
        guard let part = avatar?.split(separator: ";").last(where: { $0.hasPrefix("https://") })
        else { return nil }
        return URL(string: String(part))
    }

    var body: some View {
        Circle()
            .fill(V2.palette.surfaceRaised)
            .overlay {
                Text(String(profile.displayName.prefix(1)).uppercased())
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(V2.palette.text)
            }
            .overlay {
                if let url = Self.picture(for: profile.avatar) {
                    CachedImage(url: url).clipShape(Circle())
                }
            }
            .overlay { Circle().strokeBorder(V2.palette.edge, lineWidth: 1) }
            .frame(width: size, height: size)
    }
}
