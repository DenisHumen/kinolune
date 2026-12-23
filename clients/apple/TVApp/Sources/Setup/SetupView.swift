// SPDX-License-Identifier: MPL-2.0
// TV-008: «Set up this Apple TV»: on the left the code for a phone or a
// computer with Kinolune, which brings its sources with passwords and its
// profiles; on the right the way without one, a source typed here. Once the
// files are being read the progress takes the place of the code.
import PACore
import SwiftUI

struct SetupView: View {
    @EnvironmentObject private var setup: SetupModel
    @EnvironmentObject private var router: AppRouter
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 44) {
                Text("Set up this Apple TV")
                    .font(.system(size: 52, weight: .bold))
                    .foregroundStyle(p.text)
                    .accessibilityIdentifier("screen-setup")
                FillCard()
                if let report = setup.report, report.files > 0, !isReceived {
                    startWatching.focusSection()
                }
                phone
                VStack(alignment: .leading, spacing: 18) {
                    if !setup.isPaired {
                        Text("No Kinolune on a phone or a computer yet?")
                            .font(.system(size: 27))
                            .foregroundStyle(p.textMuted)
                    }
                    Button { router.open(.addSource) } label: { Label("Add manually", systemImage: "plus") }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("setup-add-source")
                }
                .focusSection()
            }
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .v2Background()
        .onAppear { setup.waitForPhone() }
        .onDisappear { setup.stopWaiting() }
    }

    @ViewBuilder
    private var phone: some View {
        switch setup.phone {
        case .idle where setup.isPaired:
            card {
                Text("This Apple TV is already set up with your devices.").font(.system(size: 34, weight: .semibold)).foregroundStyle(p.text)
                Text(setup.devices.filter { !$0.thisDevice }.map(\.name).joined(separator: ", "))
                    .font(.system(size: 28)).foregroundStyle(p.accent2).accessibilityIdentifier("setup-devices")
            }
        case .idle:
            card { ProgressView() }
        case let .waiting(offer):
            HStack(spacing: 70) {
                QRCode(text: offer.qr).frame(width: 360, height: 360).accessibilityIdentifier("setup-qr")
                VStack(alignment: .leading, spacing: 22) {
                    Text("Transfer settings from your phone")
                        .font(.system(size: 40, weight: .bold)).foregroundStyle(p.text)
                    Text("On your phone open Kinolune → Settings → Devices → «Set up a new device» and point the camera at this code. Sources with their passwords and profiles come over by themselves.")
                        .font(.system(size: 27)).foregroundStyle(p.textMuted).fixedSize(horizontal: false, vertical: true)
                    Text("No camera? Type this code on the phone: \(Self.spaced(offer.code))")
                        .font(.system(size: 27, weight: .semibold)).foregroundStyle(p.accent2)
                        .accessibilityIdentifier("setup-code")
                }
                .frame(width: 860, alignment: .leading)
            }
            .padding(44)
            .glass(.regular, cornerRadius: V2.panelRadius)
        case let .received(got):
            card {
                Text("Settings from «\(got.deviceName)» are here")
                    .font(.system(size: 36, weight: .semibold)).foregroundStyle(p.text).accessibilityIdentifier("setup-received")
                Text(got.complete
                    ? "Profiles and their PIN locks arrive in a moment."
                    : "The devices are linked, but the settings did not arrive. Add sources here or try again from the phone.")
                    .font(.system(size: 27)).foregroundStyle(p.textMuted)
                startWatching
            }
        case let .failed(text):
            card {
                Text(text).font(.system(size: 30)).foregroundStyle(p.text).accessibilityIdentifier("setup-error")
                Button("Get a new code") { setup.waitForPhone() }.buttonStyle(PillButtonStyle(kind: .primary))
            }
        }
    }

    private var isReceived: Bool {
        if case .received = setup.phone { return true }
        return false
    }

    private var startWatching: some View {
        Button("Start watching") {
            router.popToRoot(in: .settings)
            router.selection = .home
        }
        .buttonStyle(PillButtonStyle(kind: .primary))
        .accessibilityIdentifier("setup-done")
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 20, content: content)
            .padding(44)
            .frame(maxWidth: 1300, alignment: .leading)
            .glass(.regular, cornerRadius: V2.panelRadius)
            .focusSection()
    }

    /// "123 456"
    private static func spaced(_ code: String) -> String { code.prefix(3) + " " + code.dropFirst(3) }
}

/// The scan that runs, or how the last one ended. Nothing otherwise.
struct FillCard: View {
    @EnvironmentObject private var setup: SetupModel
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        if let progress = setup.progress {
            HStack(spacing: 40) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(Self.title(progress))
                        .font(.system(size: 30, weight: .semibold)).foregroundStyle(p.text)
                        .accessibilityIdentifier("fill-progress")
                    if progress.total > 0 {
                        ProgressBar(progress: max(0.01, Double(progress.done) / Double(progress.total))).clipShape(Capsule())
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 900, alignment: .leading)
                Button("Stop") { setup.stopFilling() }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("fill-stop")
            }
            .padding(36)
            .glass(.regular, cornerRadius: V2.panelRadius)
            .focusSection()
        } else if let report = setup.report {
            VStack(alignment: .leading, spacing: 8) {
                Text(report.cancelled ? String(localized: "Stopped") : String(localized: "Files found: \(Int(report.files))"))
                    .font(.system(size: 29, weight: .semibold)).foregroundStyle(p.text).accessibilityIdentifier("fill-report")
                ForEach(report.errors.prefix(3), id: \.self) { error in
                    Text(error).font(.system(size: 24)).foregroundStyle(p.textMuted).lineLimit(2)
                }
            }
        }
    }

    static func title(_ p: FillProgress) -> String {
        switch p.stage {
        case .connecting: String(localized: "Connecting…")
        case .listing: String(localized: "Looking for files… found: \(Int(p.files))")
        case .reading: String(localized: "Reading files: \(Int(p.done)) of \(Int(p.total))")
        case .details: String(localized: "Posters and descriptions: \(Int(p.done)) of \(Int(p.total))")
        }
    }
}

// MARK: - A source typed here

/// Servers on this network, by the core's Bonjour browser.
@MainActor
private final class NearbyServers: ObservableObject {
    @Published private(set) var found: [LanService] = []
    private var discovery: LanDiscovery?

    private final class Listener: DiscoveryListener, @unchecked Sendable {
        let tell: @Sendable ([LanService]) -> Void
        init(_ tell: @escaping @Sendable ([LanService]) -> Void) { self.tell = tell }
        func servicesChanged(services: [LanService]) { tell(services) }
    }

    func start() {
        guard discovery == nil, !ProcessInfo.processInfo.arguments.contains(FixtureLibrary.launchArgument) else { return }
        let made = LocalNetwork.makeDiscovery()
        discovery = made
        try? made.listen(listener: Listener { [weak self] services in
            Task { @MainActor in self?.found = services.filter { $0.url != nil } }
        })
        try? made.browse(kinds: [.smb, .webDav, .webDavs])
    }

    func stop() {
        discovery?.shutdown()
        discovery = nil
    }
}

struct AddSourceView: View {
    @EnvironmentObject private var setup: SetupModel
    @EnvironmentObject private var router: AppRouter
    @StateObject private var nearby = NearbyServers()
    @State private var kind: NewSourceKind = .smb
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var shares: [String] = []
    @State private var error: String?
    @State private var busy = false
    /// The server ``shares`` are of.
    @State private var server = ""
    /// The remote goes to the folders as they come.
    @FocusState private var focus: String?
    private var p: RedesignPalette { V2.palette }

    private var isFilled: Bool { !address.trimmingCharacters(in: .whitespaces).isEmpty }
    /// `nas` without a folder: the shares can be listed.
    private var needsShare: Bool {
        guard kind == .smb, isFilled else { return false }
        return !address.replacingOccurrences(of: "smb://", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/")).contains("/")
    }

    var body: some View {
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 80) {
                form.frame(width: 900, alignment: .leading).focusSection()
                side.frame(maxWidth: .infinity, alignment: .leading).focusSection()
            }
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.vertical, Theme.safeVertical)
        }
        .v2Background()
        .onAppear { nearby.start() }
        .onDisappear { nearby.stop() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text("Add source")
                .font(.system(size: 52, weight: .bold)).foregroundStyle(p.text).accessibilityIdentifier("screen-add-source")
            HStack(spacing: 20) {
                ForEach([NewSourceKind.smb, .webDav], id: \.self) { item in
                    Button(item == .smb ? "SMB" : "WebDAV") { kind = item; shares = [] }
                        .buttonStyle(SectionPillStyle(selected: kind == item))
                        .accessibilityIdentifier(item == .smb ? "add-kind-smb" : "add-kind-webdav")
                }
            }
            // Examples, not translated.
            TextField(kind == .smb ? String("nas.local/Movies") : String("https://nas.local/dav"), text: $address)
                .keyboardType(.URL).accessibilityIdentifier("add-address").accessibilityLabel("Server address")
            TextField("Username (optional)", text: $username)
                .keyboardType(.asciiCapable).accessibilityIdentifier("add-username")
            SecureField("Password (optional)", text: $password).accessibilityIdentifier("add-password")
            if let error {
                Text(error)
                    .font(.system(size: 27)).foregroundStyle(p.accent2)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("add-error")
            }
            HStack(spacing: 24) {
                Button { needsShare ? listShares() : add(address) } label: {
                    // The text stays in place: the button keeps its size.
                    Text(needsShare ? "Choose a folder" : "Add and scan")
                        .opacity(busy ? 0 : 1)
                        .overlay { if busy { ProgressView() } }
                }
                .buttonStyle(PillButtonStyle(kind: .primary))
                // Not while busy: a disabled button loses the remote's focus.
                .disabled(!isFilled)
                .accessibilityIdentifier("add-submit")
            }
            Text("The password stays in this Apple TV's Keychain.")
                .font(.system(size: 23)).foregroundStyle(p.textMuted)
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    @ViewBuilder
    private var side: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !shares.isEmpty {
                heading("Shared folder")
                ForEach(shares, id: \.self) { share in
                    choice(share, icon: .folder, id: "add-share-" + share) {
                        // Choosing is adding: nothing is left to fill in.
                        add(server.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/" + share)
                    }
                    .focused($focus, equals: share)
                }
            } else {
                heading("On this network")
                if nearby.found.isEmpty {
                    Text("Looking for shares… nothing found yet.").font(.system(size: 25)).foregroundStyle(p.textMuted)
                }
                ForEach(nearby.found, id: \.url) { service in
                    choice(service.instance, icon: .networkShare, id: "add-server-" + service.instance) {
                        kind = service.kind == .smb ? .smb : .webDav
                        address = (service.url ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        error = nil
                    }
                }
            }
        }
        .padding(.top, 90)
    }

    private func heading(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 30, weight: .semibold)).foregroundStyle(p.text.opacity(0.9))
    }

    private func choice(_ title: String, icon: PaIcon, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 20) {
                icon.image().resizable().frame(width: 36, height: 36)
                Text(title).font(.system(size: 28, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(ChoiceStyle())
        .accessibilityIdentifier(id)
    }

    private func listShares() {
        run {
            switch await setup.shares(host: address, username: username, password: password) {
            case let .success(found) where found.isEmpty: error = String(localized: "The server has no shared folders for this user.")
            case let .success(found):
                server = address
                shares = found
                // Once the rows are there.
                try? await Task.sleep(for: .milliseconds(100))
                focus = found.first
            case let .failure(failure): error = failure.text
            }
        }
    }

    private func add(_ address: String) {
        let visit = router.visit(of: .addSource)
        run {
            error = await setup.add(NewSourceForm(kind: kind, address: address, username: username, password: password))
            // Back to where the progress is.
            if error == nil {
                password = ""
                router.close(.addSource, in: .settings, visit: visit)
            }
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            await work()
            busy = false
        }
    }
}

private struct ChoiceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? V2.palette.focusLabel : V2.palette.text)
                .padding(.horizontal, 24).padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: V2.artRadius, style: .continuous)
                    .fill(focused ? V2.palette.focusFill : V2.palette.text.opacity(0.06)))
                .scaleEffect(focused ? 1.02 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
