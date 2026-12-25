// SPDX-License-Identifier: MPL-2.0
// EXT-005: where to play. The same rows for a title that will start and for
// the one that plays (EXT-002).
import SwiftUI
import WatchRemoteKit

struct DevicesScreen: View {
    @ObservedObject var model: TitleModel
    @EnvironmentObject private var router: Router

    var body: some View {
        Group {
            if let all = model.devices?.devices, !all.isEmpty {
                list(all)
            } else if let trouble = model.devicesTrouble {
                StateMessage(trouble) { read() }
            } else if model.devices != nil {
                StateMessage(icon: "tv.slash", text: Text("Open Kinolune on the TV"), button: "Try again") { read() }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Play on")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { read() }
    }

    private func list(_ all: [WatchDevice]) -> some View {
        let away = all.filter(\.away)
        return List {
            // A heading only when there are two places to tell apart.
            if away.isEmpty {
                rows(all)
            } else {
                Section("At home") { rows(all.filter { !$0.away }) }
                Section("Away") { rows(away) }
            }
        }
    }

    private func rows(_ devices: [WatchDevice]) -> some View {
        ForEach(devices) { device in
            Button {
                model.pick(device)
                router.back()
            } label: {
                DeviceRow(device: device, selected: device.id == model.device?.id)
            }
        }
    }

    private func read() { Task { await model.loadDevices() } }
}

/// Which device plays: choosing a free one moves the title there.
struct RemoteDevicesScreen: View {
    @EnvironmentObject private var remote: WatchRemote
    @EnvironmentObject private var router: Router

    var body: some View {
        List {
            ForEach(remote.devices) { device in
                Button { choose(device) } label: {
                    DeviceRow(
                        device: device, selected: remote.player?.device == device.id,
                        moving: remote.moving == device.id)
                }
                .disabled(remote.moving != nil)
            }
            if remote.failed {
                Text("Did not work")
                    .font(.footnote)
                    .foregroundStyle(WatchPalette.current.danger)
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Play on")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choose(_ device: WatchDevice) {
        guard device.id != remote.player?.device else { return router.back() }
        Task {
            await remote.select(device)
            // Not when the person has already gone back.
            if !remote.failed, router.path.last == .remoteDevices { router.back() }
        }
    }
}

private struct DeviceRow: View {
    let device: WatchDevice
    let selected: Bool
    var moving = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: device.kind.icon)
                .foregroundStyle(WatchPalette.current.muted)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(2)
                if device.plays {
                    Text("Playing").font(.footnote).foregroundStyle(WatchPalette.current.muted)
                }
            }
            Spacer(minLength: 4)
            if moving {
                ProgressView().frame(width: 20, height: 20)
            } else if selected {
                Image(systemName: "checkmark").foregroundStyle(WatchPalette.current.accent)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
