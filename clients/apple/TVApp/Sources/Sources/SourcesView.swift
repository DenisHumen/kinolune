// SPDX-License-Identifier: MPL-2.0
// TV-008 (partly, with TV-009): Settings → Sources. The sources of the
// library this Apple TV reads (`sources` of the core), whether each one
// answers on this network, and the password a source needs on this device
// (kept in the Keychain through the core). Adding one and the code for a
// phone are in Setup/ (TV-008).
// DSN-030 (v2): the system list over the ambient background.
import OSLog
import PACore
import SwiftUI

@MainActor
final class SourcesModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        var source: LibrarySource
        /// Result of the last check made here.
        var check: PlayCheck?
        var checking = false
        var id: Int64 { source.id }
    }

    /// The sheet that asks for the password of a source.
    struct PasswordForm: Equatable {
        var row: Row
        /// The last password was refused.
        var refused = false
        var checking = false
    }

    private static let logger = Logger(subsystem: "app.kinolune.tv", category: "sources")

    @Published private(set) var rows: [Row] = []
    @Published private(set) var error: String?
    @Published var passwordFor: PasswordForm?
    /// The last password that was sent: the sheet hears only of that one.
    private var passwordTry = 0

    private let library: PlaybackLibrary?

    init(library: PlaybackLibrary?) { self.library = library }

    func load() async {
        guard let library else {
            error = String(localized: "The library is not open.")
            return
        }
        let result = await Task.detached { Result { try library.sources() } }.value
        switch result {
        case let .success(list):
            let old = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.check) })
            rows = list.map { Row(source: $0, check: old[$0.id] ?? nil) }
            error = nil
        case let .failure(e):
            error = BrowseModel.describe(e)
        }
    }

    /// A source that answers and was never read is read at once: one from
    /// another device waited for its password or for its server (BUG-261).
    func check(_ id: Int64, setup: SetupModel) async {
        guard let library, let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].checking = true
        let check = await Task.detached { library.checkSource(id: id) }.value
        switch check {
        case let .unreachable(details), let .notFound(details), let .failed(details):
            Self.logger.error("source \(id): \(details, privacy: .private)")
        case .ready, .passwordNeeded:
            break
        }
        await load()
        // It did not answer before, or was not checked here yet.
        var newly = false
        if let j = rows.firstIndex(where: { $0.id == id }) {
            newly = rows[j].check != .ready
            rows[j].check = check
            rows[j].checking = false
        }
        if check == .ready { await setup.answers(source: id, newly: newly) }
    }

    /// The sheet stays until the source has answered, and after a refusal
    /// (BUG-734). Closed meanwhile, it stays closed.
    func setPassword(_ password: String, for id: Int64, setup: SetupModel) async {
        guard let library else { return }
        passwordTry += 1
        let number = passwordTry
        passwordFor?.checking = true
        let result = await Task.detached { Result { try library.setSourcePassword(sourceID: id, password: password) } }.value
        if case .success = result { setup.passwordChanged(source: id) }
        await check(id, setup: setup)
        if number == passwordTry, let form = passwordFor, form.checking {
            let refused = rows.first { $0.id == id }?.check.isPasswordNeeded ?? false
            if case .success = result, refused {
                passwordFor = PasswordForm(row: form.row, refused: true)
            } else {
                passwordFor = nil
            }
        }
        // After the check: its reload clears the error of the list.
        if case let .failure(e) = result {
            let details = PlayerModel.describe(e)
            Self.logger.error("password not saved: \(details, privacy: .private)")
            error = String(localized: "The password could not be saved.")
        }
    }

    /// One line about the state of a source. The words of the core are
    /// English: they go to the log only (BUG-734).
    static func status(of row: Row) -> String {
        if row.checking { return String(localized: "Checking…") }
        switch row.check {
        case .ready?: return String(localized: "Connected")
        case .passwordNeeded?: return String(localized: "Needs a password")
        case .unreachable?: return String(localized: "Not answering")
        case .notFound?: return String(localized: "Not found")
        case .failed?: return String(localized: "Could not connect")
        case nil: break
        }
        if row.source.passwordMissing { return String(localized: "Needs a password on this Apple TV") }
        if !row.source.enabled { return String(localized: "Turned off") }
        switch row.source.online {
        case true?: return String(localized: "Connected")
        case false?: return String(localized: "Not answering")
        case nil: return String(localized: "Not checked yet")
        }
    }
}

struct SourcesView: View {
    @StateObject private var model: SourcesModel
    @EnvironmentObject private var setup: SetupModel
    @EnvironmentObject private var router: AppRouter
    /// Nothing before the first answer: the first row takes the focus, and
    /// the order depends on whether there are sources.
    @State private var loaded = false

    init(library: PlaybackLibrary?) {
        _model = StateObject(wrappedValue: SourcesModel(library: library))
    }

    var body: some View {
        ZStack {
            List {
                if loaded {
                    if model.rows.isEmpty { actions }
                    Section {
                        if model.rows.isEmpty {
                            Text(model.error ?? String(localized: "No sources in this library."))
                                .foregroundStyle(Theme.Color.textSecondary)
                                .accessibilityIdentifier("sources-empty")
                        }
                        if let error = model.error, !model.rows.isEmpty {
                            // A failed action (a password the Keychain did not
                            // take) shows over the rows, not only on an empty list.
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.Color.accentText)
                                .accessibilityIdentifier("sources-error")
                        }
                        ForEach(model.rows) { row in
                            Button {
                                if row.source.passwordMissing || row.check.isPasswordNeeded {
                                    model.passwordFor = .init(row: row)
                                } else {
                                    Task { await model.check(row.id, setup: setup) }
                                }
                            } label: {
                                // System styles: they turn dark on the white of
                            // the focused row.
                            VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(row.source.name).font(.headline)
                                        Spacer()
                                        Text(row.source.kind.uppercased())
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(row.source.address)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                    Text(SourcesModel.status(of: row))
                                        .font(.callout)
                                        .foregroundStyle(row.source.passwordMissing ? .primary : .secondary)
                                        .accessibilityIdentifier("source-status-\(row.id)")
                                }
                                .padding(.vertical, 6)
                            }
                            .accessibilityIdentifier("source-\(row.id)")
                            .contextMenu {
                                Button("Check Connection") { Task { await model.check(row.id, setup: setup) } }
                                Button("Enter Password") { model.passwordFor = .init(row: row) }
                            }
                        }
                    } header: {
                        Text("Sources")
                    }
                    if !model.rows.isEmpty { actions }
                }
            }
            .disabled(model.passwordFor != nil)

            if let form = model.passwordFor {
                V2.palette.bg.opacity(0.7).ignoresSafeArea()
                SourcePasswordSheet(
                    sourceName: form.row.source.name,
                    username: form.row.source.username,
                    refused: form.refused,
                    checking: form.checking,
                    onSubmit: { pw in Task { await model.setPassword(pw, for: form.row.id, setup: setup) } },
                    onCancel: { model.passwordFor = nil }
                )
            }
        }
        .padding(.vertical, Theme.safeVertical)
        .v2Background()
        .task {
            await model.load()
            loaded = true
        }
        .onChange(of: setup.progress == nil) { _, _ in Task { await model.load() } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen-sources")
    }

    /// TV-008: adding and reading them on the TV itself. Under the sources,
    /// above the note that there are none.
    private var actions: some View {
        Section {
            FillCard()
            Button("Transfer settings from your phone") { router.open(.setup) }
                .accessibilityIdentifier("sources-phone")
            Button("Add manually") { router.open(.addSource) }
                .accessibilityIdentifier("sources-add")
            Button("Scan again") { setup.fill() }
                .disabled(setup.progress != nil || model.rows.isEmpty)
                .accessibilityIdentifier("sources-scan")
        }
    }
}

private extension Optional where Wrapped == PlayCheck {
    var isPasswordNeeded: Bool {
        if case .passwordNeeded? = self { return true }
        return false
    }
}
