// SPDX-License-Identifier: MPL-2.0
// EXT-002: what plays, its keys, the volume on the crown.
import SwiftUI
import WatchKit
import WatchRemoteKit

struct RemoteScreen: View {
    @EnvironmentObject private var remote: WatchRemote
    @EnvironmentObject private var router: Router
    /// It has shown a player: only then its end closes the page.
    @State private var played = false

    var body: some View {
        Group {
            switch remote.screen {
            case .connecting:
                ProgressView()
            case .phoneAway:
                StateMessage(.phoneAway) { Task { await remote.refresh() } }
            case .idle:
                StateMessage(icon: "play.slash", text: Text("Nothing is playing"))
            case let .playing(player):
                PlayerScreen(remote: remote, player: player)
            }
        }
        .onChange(of: remote.screen, initial: true) { _, screen in
            switch screen {
            case .playing: played = true
            case .idle: if played { router.closeRemote() }
            case .connecting, .phoneAway: break
            }
        }
    }
}

private struct PlayerScreen: View {
    @ObservedObject var remote: WatchRemote
    let player: WatchPlayer
    @EnvironmentObject private var router: Router

    @State private var crown = 0.0
    /// The volume shows while the crown turns and a moment after.
    @State private var turning = PlayerScreen.showsVolume
    @State private var turned: Task<Void, Never>?

    var body: some View {
        // The crown is the volume here, so nothing scrolls: a small watch and
        // large text get smaller keys, then lose the second line.
        ViewThatFits(in: .vertical) {
            content(play: 64, side: 46)
            content(play: 54, side: 42)
            content(play: 46, side: 40, second: false)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .scenePadding(.horizontal)
        .padding(.bottom, 10)
        .ignoresSafeArea(.container, edges: .bottom)
        .focusable()
        .digitalCrownRotation(
            $crown, from: 0, through: 100, by: Double(WatchRemote.volumeStep), sensitivity: .low,
            isContinuous: false, isHapticFeedbackEnabled: true
        )
        .onChange(of: crown) { _, value in turn(to: value) }
        .onChange(of: player.volume, initial: true) { _, volume in
            if !turning { crown = Double(volume) }
        }
        .onChange(of: remote.failed) { _, failed in
            if failed { WKInterfaceDevice.current().play(.failure) }
        }
        .onDisappear {
            turned?.cancel()
            turning = false
        }
    }

    private func content(play: CGFloat, side: CGFloat, second: Bool = true) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 1) {
                Text(player.title).font(.headline).lineLimit(1)
                if second, let subtitle = player.subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(WatchPalette.current.muted).lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: player.title))
            .accessibilityValue(Text(verbatim: player.subtitle ?? ""))
            Spacer(minLength: 4)
            HStack(spacing: 10) {
                SideKey(icon: "gobackward.10", label: "Back 10 seconds", size: side) { press(.skipBack) }
                playKey(play)
                SideKey(icon: "goforward.10", label: "Forward 10 seconds", size: side) { press(.skipForward) }
            }
            Spacer(minLength: 4)
            Group {
                if turning { VolumeLine(volume: player.volume) } else { TimeLine(remote: remote, player: player) }
            }
            .padding(.horizontal, 6)
            HStack(spacing: 6) {
                NavigationLink(value: Route.remoteDevices) { Text(player.name) }
                    .buttonStyle(SoftButtonStyle(height: 32))
                    .accessibilityLabel(Text("Playing on \(player.name)"))
                if player.hasNext {
                    Button { press(.next) } label: { Image(systemName: "forward.end.fill") }
                        .buttonStyle(SoftButtonStyle(height: 32))
                        .frame(width: 48)
                        .accessibilityLabel(Text("Next episode"))
                }
            }
            .padding(.top, 8)
        }
    }

    private func playKey(_ size: CGFloat) -> some View {
        Button { Task { await remote.togglePlay() } } label: {
            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(WatchPalette.current.onAccent)
                .frame(width: size, height: size)
                .background(WatchPalette.current.accent, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(Text(player.playing ? "Pause" : "Play"))
        // VoiceOver may use the crown for itself.
        .accessibilityAction(named: Text("Louder")) { press(.volumeUp) }
        .accessibilityAction(named: Text("Quieter")) { press(.volumeDown) }
        .mainAction()
    }

    private func press(_ key: WatchKey) { Task { await remote.press(key) } }

    private func turn(to value: Double) {
        guard Int(value) != player.volume else { return }
        turning = true
        remote.turnVolume(to: Int(value))
        turned?.cancel()
        turned = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            turning = false
            // Where the device really is: else the next turn would jump.
            if let volume = remote.player?.volume { crown = Double(volume) }
        }
    }

    /// Only for a picture of the volume without a hand on the crown.
    private static var showsVolume: Bool {
        #if DEBUG
        return Fixture.current == .volume
        #else
        return false
        #endif
    }
}

private struct SideKey: View {
    let icon: String
    let label: LocalizedStringKey
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(WatchPalette.current.text)
                .frame(width: size, height: size)
                .background(WatchPalette.soft, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(Text(label))
    }
}

private struct TimeLine: View {
    let remote: WatchRemote
    let player: WatchPlayer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let position = remote.positionMs(at: context.date)
            VStack(spacing: 4) {
                // Always there: the row does not jump when the length comes.
                Bar(value: player.durationMs > 0 ? Double(position) / Double(player.durationMs) : 0)
                HStack {
                    Text(verbatim: CardText.clock(position))
                    Spacer()
                    if player.durationMs > 0 {
                        Text(verbatim: "\u{2212}" + CardText.clock(player.durationMs - position))
                    }
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(WatchPalette.current.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct VolumeLine: View {
    let volume: Int

    var body: some View {
        VStack(spacing: 4) {
            Bar(value: Double(volume) / 100, height: 8)
            HStack {
                Text("Volume")
                Spacer()
                Text(verbatim: "\(volume) %")
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(WatchPalette.current.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Volume"))
        .accessibilityValue(Text(verbatim: "\(volume) %"))
    }
}
