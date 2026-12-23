// SPDX-License-Identifier: MPL-2.0
// EXT-002: one screen: what plays, its keys, the volume on the crown.
import SwiftUI
import WatchKit
import WatchRemoteKit

struct RemoteScreen: View {
    @ObservedObject var remote: WatchRemote
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            Group {
                switch remote.screen {
                case .connecting:
                    ProgressView()
                case .phoneAway:
                    Message(icon: "iphone.slash", text: "iPhone is not nearby") {
                        Task { await remote.refresh() }
                    }
                case .idle:
                    Message(icon: "play.slash", text: "Nothing is playing")
                case let .playing(player):
                    PlayerScreen(remote: remote, player: player, choosing: $choosing)
                }
            }
        }
        .sheet(isPresented: $choosing) { DeviceList(remote: remote) }
        #if DEBUG
        // With FixtureLink: the list for a screenshot.
        .task(id: remote.player == nil) {
            if remote.player != nil, UserDefaults.standard.bool(forKey: "WatchFixtureDevices") { choosing = true }
        }
        #endif
        .onChange(of: remote.player == nil) { _, gone in
            if gone { choosing = false }
        }
    }
}

private struct Message: View {
    let icon: String
    let text: LocalizedStringKey
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(WatchPalette.current.muted)
                .accessibilityHidden(true)
            Text(text).font(.headline).multilineTextAlignment(.center)
            if let retry { Button("Try again", action: retry).padding(.top, 4) }
        }
        .padding(.horizontal)
    }
}

private struct PlayerScreen: View {
    @ObservedObject var remote: WatchRemote
    let player: WatchPlayer
    @Binding var choosing: Bool

    @State private var crown = 0.0
    /// The volume shows while the crown turns and a moment after.
    @State private var turning = false
    @State private var turned: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 1) {
                Text(player.title).font(.headline).lineLimit(1)
                if let subtitle = player.subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(WatchPalette.current.muted).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                SideKey(icon: "gobackward.10", label: "Back 10 seconds") { press(.skipBack) }
                playKey
                SideKey(icon: "goforward.10", label: "Forward 10 seconds") { press(.skipForward) }
            }
            Spacer(minLength: 0)
            if turning { VolumeLine(volume: player.volume) } else { TimeLine(remote: remote, player: player) }
        }
        .padding(.horizontal, 4)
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
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { choosing = true } label: { Image(systemName: kind.icon) }
                    .accessibilityLabel(Text("Playing on \(player.name)"))
            }
            if player.hasNext {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { press(.next) } label: { Image(systemName: "forward.end.fill") }
                        .accessibilityLabel(Text("Next episode"))
                }
            }
        }
    }

    private var kind: WatchDevice.Kind {
        remote.devices.first { $0.id == player.device }?.kind ?? .tv
    }

    private var playKey: some View {
        Button { Task { await remote.togglePlay() } } label: {
            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(WatchPalette.current.onAccent)
                .frame(width: 62, height: 62)
                .background(WatchPalette.current.accent, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(player.playing ? "Pause" : "Play"))
        .handGestureShortcut11()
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
}

private struct SideKey: View {
    let icon: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(width: 46, height: 46).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

private struct TimeLine: View {
    let remote: WatchRemote
    let player: WatchPlayer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let position = remote.positionMs(at: context.date)
            VStack(spacing: 2) {
                if player.durationMs > 0 {
                    ProgressView(value: Double(position), total: Double(player.durationMs))
                        .tint(WatchPalette.current.accent)
                }
                HStack {
                    Text(Self.time(position))
                    Spacer()
                    if player.durationMs > 0 { Text("-" + Self.time(player.durationMs - position)) }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(WatchPalette.current.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func time(_ ms: Int) -> String {
        let d = Duration.seconds(max(0, ms) / 1000)
        return ms >= 3_600_000 ? d.formatted(.time(pattern: .hourMinuteSecond))
            : d.formatted(.time(pattern: .minuteSecond))
    }
}

private struct VolumeLine: View {
    let volume: Int

    var body: some View {
        VStack(spacing: 2) {
            ProgressView(value: Double(volume), total: 100).tint(WatchPalette.current.accent)
            HStack {
                Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                Spacer()
                Text("\(volume)%")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(WatchPalette.current.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Volume"))
        .accessibilityValue(Text("\(volume)%"))
    }
}

/// Which device plays: choosing a free one moves the title there.
private struct DeviceList: View {
    @ObservedObject var remote: WatchRemote
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(remote.devices) { device in
                    Button { choose(device) } label: { row(device) }
                        .disabled(remote.moving != nil)
                }
                if remote.failed {
                    Text("Did not work").font(.footnote).foregroundStyle(WatchPalette.current.danger)
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Play on")
        }
    }

    private func row(_ device: WatchDevice) -> some View {
        HStack {
            Image(systemName: device.kind.icon).frame(width: 26).accessibilityHidden(true)
            Text(device.name).lineLimit(2)
            Spacer(minLength: 4)
            if remote.moving == device.id {
                ProgressView().frame(width: 20, height: 20)
            } else if remote.player?.device == device.id {
                Image(systemName: "checkmark").foregroundStyle(WatchPalette.current.accent)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(remote.player?.device == device.id ? .isSelected : [])
    }

    private func choose(_ device: WatchDevice) {
        guard device.id != remote.player?.device else { return dismiss() }
        Task {
            await remote.select(device)
            if !remote.failed { dismiss() }
        }
    }
}

private extension WatchDevice.Kind {
    var icon: String {
        switch self {
        case .phone: "iphone"
        case .tablet: "ipad"
        case .tv: "tv"
        case .desktop: "desktopcomputer"
        }
    }
}

private extension View {
    /// Double tap of the fingers plays and pauses (watchOS 11).
    @ViewBuilder
    func handGestureShortcut11() -> some View {
        if #available(watchOS 11.0, *) { handGestureShortcut(.primaryAction) } else { self }
    }
}
