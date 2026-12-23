// SPDX-License-Identifier: MPL-2.0
// TV-011: «Кто смотрит?» — the profile picker at launch and from Settings,
// on the system focus engine (avatars as focusable cards), and the gate
// that covers the app with the picker or a PIN pad.
// DSN-030 (v2): ambient background, avatars in the palette's colours with
// the system card lift, names under them; the PIN pad on a glass panel.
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
                .glass(.regular, cornerRadius: V2.panelRadius)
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
                .font(.system(size: 64, weight: .bold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier("profile-picker")
            HStack(spacing: 60) {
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
    /// The picker's focus: bound on the button itself (the captions under
    /// it are not focusable).
    var focus: FocusState<Int64?>.Binding
    let action: () -> Void

    private var focused: Bool { focus.wrappedValue == profile.id }

    var body: some View {
        VStack(spacing: 26) {
            Button(action: action) {
                ProfileAvatar(profile: profile, size: 220)
            }
            .buttonStyle(AvatarButtonStyle())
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
                        .font(.system(size: 32, weight: .semibold))
                }
                .foregroundStyle(focused ? V2.palette.text : V2.palette.text.opacity(0.75))
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(active ? V2.palette.accent2 : V2.palette.textMuted)
            }
            .offset(y: focused ? 14 : 0)
            .animation(.easeOut(duration: 0.2), value: focused)
            .accessibilityHidden(true)
        }
        .frame(width: 260)
    }

    private var caption: String {
        var parts: [String] = []
        if profile.isKid { parts.append(String(localized: "Kid")) }
        if let age = profile.maxAge { parts.append("\(age)+") }
        if active { parts.append(String(localized: "Current")) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}

/// Focus of an avatar: it grows (×1.1) with a soft shadow and a ring of
/// the second accent; Reduce Motion keeps the size.
private struct AvatarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AvatarBody(configuration: configuration)
    }
}

private struct AvatarBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .overlay {
                Circle().strokeBorder(V2.palette.accent2, lineWidth: focused ? 5 : 0)
                    .padding(-12)
            }
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 1.02 : (focused ? 1.1 : 1)))
            .shadow(color: .black.opacity(focused ? 0.5 : 0.2), radius: focused ? 36 : 12, y: focused ? 22 : 6)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.32, dampingFraction: 0.7), value: focused)
    }
}

/// A round avatar: the colour of the profile's palette index and its
/// initial (the apps store a palette index or an asset name).
struct ProfileAvatar: View {
    let profile: TVProfile
    var size: CGFloat = 120

    /// Colours of the v2 palette (DSN-030: no literal colours); an index
    /// out of range wraps, an asset name hashes.
    static let palette: [Color] = {
        let p = V2.palette
        return [p.accent, p.accent2, p.accentPressed, p.textMuted, p.accent.opacity(0.7),
                p.accent2.opacity(0.7), p.surfaceRaised, p.edgeStrong]
    }()

    /// The picture of an avatar (BUG-133): the phone app stores
    /// `twitch:<id>;color:<n>;<https URL>` for the photo of a Twitch
    /// account, `color:<n>` for a plain one.
    static func picture(for avatar: String?) -> URL? {
        guard let part = avatar?.split(separator: ";").last(where: { $0.hasPrefix("https://") })
        else { return nil }
        return URL(string: String(part))
    }

    static func color(for avatar: String?) -> Color {
        guard let avatar, !avatar.isEmpty else { return palette[0] }
        if let part = avatar.split(separator: ";").first(where: { $0.hasPrefix("color:") }),
           let n = Int(part.dropFirst("color:".count)) {
            return palette[((n % palette.count) + palette.count) % palette.count]
        }
        let index = Int(avatar) ?? avatar.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[((index % palette.count) + palette.count) % palette.count]
    }

    var body: some View {
        Circle()
            .fill(V2.palette.surface)
            .overlay { Circle().fill(Self.color(for: profile.avatar)) }
            .overlay {
                // Soft light from the top: the avatar reads as a lit object.
                Circle().fill(LinearGradient(
                    colors: [V2.palette.text.opacity(0.22), .clear, V2.palette.bg.opacity(0.35)],
                    startPoint: .top, endPoint: .bottom
                ))
            }
            .overlay {
                Text(String(profile.displayName.prefix(1)).uppercased())
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(V2.palette.onAccent)
            }
            .overlay {
                if let url = Self.picture(for: profile.avatar) {
                    CachedImage(url: url).clipShape(Circle())
                }
            }
            .frame(width: size, height: size)
    }
}
