// SPDX-License-Identifier: MPL-2.0
// TV-011: «Состояние» — what the app and the library are, read-only: app
// and core versions, the build flavour, the library database, what the
// active profile sees, and each source with its last scan and last error.
// The TV does not probe the sources itself; reachability is what the last
// scan found.
// DSN-030 (v2): the system list over the ambient background.
import SwiftUI

struct StatusView: View {
    @EnvironmentObject private var profiles: ProfileModel
    @EnvironmentObject private var library: LibraryModel
    @State private var status: TVLibraryStatus?
    @State private var loaded = false

    var body: some View {
        List {
            Section("App") {
                row("App version", SettingsView.appVersion, id: "status-app-version")
                row("Core version", BuildInfo.core, id: "status-core-version")
                row("Build flavour", BuildInfo.flavor.rawValue, id: "status-flavor")
            }
            Section("Library") {
                if let status {
                    row("Database", status.databasePath, id: "status-db-path")
                    row("Movies", "\(status.movies)", id: "status-movies")
                    row("TV shows", "\(status.shows)", id: "status-shows")
                    row("Last scan", status.lastScan.map(Self.format) ?? "Never", id: "status-last-scan")
                } else if loaded {
                    row("Database", "Unavailable", id: "status-db-path")
                } else {
                    ProgressView()
                }
                row("Image cache", ByteCountFormatter.string(fromByteCount: library.cacheBytes, countStyle: .file),
                    id: "status-cache")
            }
            Section("Profile") {
                row("Profile", profiles.active?.displayName ?? "—", id: "status-profile")
                if let age = profiles.active?.maxAge {
                    row("Rating limit", "\(age)+", id: "status-rating-limit")
                }
                row("Profiles", "\(profiles.profiles.count)", id: "status-profile-count")
                row("Parent PIN", profiles.hasParentPin ? "Set" : "Not set", id: "status-parent-pin")
            }
            if let status {
                Section {
                    if status.sources.isEmpty {
                        row("Sources", "None", id: "status-sources-none")
                    }
                    ForEach(status.sources) { source in
                        row(source.name, Self.state(of: source), id: "status-source-\(source.id)")
                    }
                } header: {
                    Text("Sources")
                } footer: {
                    Text("Sources are added and scanned in Kinolune on a phone or a computer.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Status")
        .accessibilityIdentifier("screen-status")
        .padding(.horizontal, Theme.safeHorizontal)
        .v2Background()
        .task {
            status = await profiles.status()
            loaded = true
        }
    }

    /// "Scanned <date>", "Scanning…" or the last error.
    static func state(of source: TVSourceStatus) -> String {
        if source.unreachable, let error = source.lastError {
            return "Unreachable: \(error)"
        }
        if let finished = source.lastScanFinished { return "Scanned " + format(finished) }
        if source.lastScanStarted != nil { return "Scanning…" }
        return "Not scanned"
    }

    static func format(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private func row(_ title: String, _ value: String, id: String) -> some View {
        // Focusable like system Settings rows; nothing happens on Select.
        Button {} label: { LabeledContent(title, value: value) }
            .accessibilityIdentifier(id)
    }
}
