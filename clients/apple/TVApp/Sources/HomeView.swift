// SPDX-License-Identifier: MPL-2.0
// TV-007: rows of the core's library (Continue Watching with Up Next,
// recently added movies and shows).
// DSN-055: the picture of the film in focus is the upper half of the page,
// one low row over its edge, the name under the card in focus; the shelves
// below stand in an even room.
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var cloud: CloudSync
    @EnvironmentObject private var account: AccountModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var profiles: ProfileModel
    @StateObject private var dwell = FocusDwell()

    @State private var top: CGFloat = 158
    @State private var topIsRead = false
    @Namespace private var page
    @Environment(\.resetFocus) private var resetFocus
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast

    private var leadRow: HomeContent.Row? { browse.home.rows.first }

    /// The film of the first row the page is about: the one in focus there,
    /// or the last that was.
    private var lead: TVItem? {
        guard !isEmpty else { return nil }
        let items = browse.home.lead
        return items.first { $0.id == leadRow.flatMap { dwell.lastInRow[$0.rawValue] } } ?? items.first
    }

    private var leadPlace: Int? { lead.flatMap { film in browse.home.lead.firstIndex { $0.id == film.id } } }

    /// The focus is on a shelf below the first row.
    private var below: Bool { dwell.litRow != nil && dwell.litRow != leadRow?.rawValue }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 28) {
                header
                content
            }
            .padding(.bottom, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .pageTop($top, read: $topIsRead)
        .scrollClipDisabled()
        .scrollTargetBehavior(TopOfPageBehavior())
        .focusScope(page)
        .onChange(of: isEmpty) { was, empty in
            // BUG-723: the library came by itself, and the buttons of the empty
            // page left with the focus: the first film takes it.
            guard was, !empty, router.selection == .home, router.stack(of: .home).isEmpty else { return }
            Task { resetFocus(in: page) }
        }
        .background(LampBackground(
            item: below ? dwell.shown : lead, art: lead.flatMap(browse.light), page: .home, picture: !below,
            place: leadPlace, near: leadPlace.map { LightArt.around($0, of: browse.home.lead.map(browse.light)) } ?? []
        ))
        .task(id: browse.home.lead.map(\.id)) {
            await LightStore.shared.warm(browse.home.lead.prefix(12).compactMap(browse.light))
        }
    }

    /// Locked settings (a kid's profile) show their PIN pad first.
    private func openSources() {
        if profiles.settingsLocked {
            router.selection = .settings
        } else {
            router.open(.setup, in: .settings)
        }
    }

    private func openAccount() {
        if profiles.settingsLocked {
            router.selection = .settings
        } else {
            router.open(.account, in: .home)
        }
    }

    /// BUG-712: the sign-in starts here, its page (QR code) opens over Home.
    private func signIn(_ provider: AccountProvider) {
        router.open(.account, in: .home)
        account.signIn(provider)
    }

    /// A kid's profile does not sign in, as it does not open Settings.
    private var signInOffered: Bool { account.phase == .signedOut && !profiles.settingsLocked }

    /// Why Home is empty and what fills it.
    private var emptyDetail: String {
        // SUB-051: they come from the person's other devices.
        if cloud.step == .waiting {
            return String(localized: "Open Kinolune once on another device of yours, with the latest version. Then everything comes by itself.")
        }
        if signInOffered {
            return String(localized: "Sign in: with Kinolune+ the library of your other devices comes by itself.")
        }
        // BUG-727: nothing comes before the person does something.
        if let held = AccountView.homeLine(cloud.step, later: cloud.later, synced: cloud.status.enabled) {
            return held
        }
        // BUG-798: they are on their way, or the cloud does not answer.
        if let joining = AccountView.joinLine(cloud.step, joining: cloud.joining, failed: cloud.joinFailed) {
            return joining
        }
        if account.phase == .signedIn, cloud.busy { return String(localized: "Syncing…") }
        if cloud.roundFailed { return String(localized: "Could not reach the cloud; we will try again") }
        return String(localized: "Movies and shows appear here after a source is scanned.")
    }

    private func startDemo() {
        Task { await browse.startDemo() }
    }

    private var isEmpty: Bool {
        switch browse.phase {
        case .loading: false
        case .failed: true
        case .ready: browse.home.isEmpty
        }
    }

    @ViewBuilder
    private var content: some View {
        switch browse.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        case let .failed(message):
            EmptyLibraryNote(
                title: String(localized: "The library could not be opened"),
                detail: message,
                id: "home-error"
            ) { reload() }
        case .ready where browse.home.isEmpty:
            EmptyLibraryNote(
                title: String(localized: "Your library is empty"),
                detail: emptyDetail,
                id: "home-empty",
                signIn: signInOffered ? signIn : nil,
                openAccount: AccountView.isAsked(cloud.step, later: cloud.later, synced: cloud.status.enabled) ? openAccount : nil,
                openSources: openSources,
                openDemo: browse.demoOffered ? startDemo : nil
            ) { reload() }
        case .ready:
            rows
        }
    }

    @ViewBuilder
    private var rows: some View {
        ForEach(browse.home.rows, id: \.self) { row in
            if row == leadRow {
                leadCards(row)
            } else {
                shelf(Self.title(row), row.rawValue, browse.home.items(row))
            }
        }
        // TV-023: the person's own playlists, each under its name.
        ForEach(browse.home.playlists) { shelf($0.name, $0.row, $0.items) }
        if browse.demo != nil { demoLine }
    }

    private static func title(_ row: HomeContent.Row) -> String {
        switch row {
        case .continueWatching: String(localized: "Continue Watching")
        case .movies: String(localized: "Recently Added Movies")
        case .shows: String(localized: "Recently Added Shows")
        case .favorites: String(localized: "Favorites")
        }
    }

    /// The first row, over the lower edge of the picture. It has no title on
    /// the screen: the pictures say what it is.
    private func leadCards(_ row: HomeContent.Row) -> some View {
        let items = browse.home.items(row)
        return CardRow(under: 0, items: items) { item in
            LeadCard(
                item: item, show: item.showID.flatMap(browse.known), isWide: item.id == items.first?.id,
                named: item.id == lead?.id && !below,
                focus: .from(dwell, row: row.rawValue, around: leadDark(item)), page: page
            ) { open(item) }
        }
        .overlay(alignment: .topLeading) { SpokenHeading(text: Self.title(row), id: row.rawValue) }
    }

    /// How dark a card of the first row is without the focus. With the focus
    /// on the tabs the film of the page stays bright: its picture and its
    /// name are on the screen.
    private func leadDark(_ item: TVItem) -> Double {
        if below { return CardLight.far }
        if dwell.litRow == nil, item.id == lead?.id { return 0 }
        return dwell.resting && !voiceOver && contrast != .increased ? CardLight.far : CardLight.neighbour
    }

    private func shelf(_ title: String, _ row: String, _ items: [TVItem]) -> some View {
        CardRow(title: title, id: row, lit: dwell.litRow == row, items: items) { item in
            PosterCard(item: item, words: .shelf, focus: .from(dwell, row: row, around: CardLight.neighbour)) {
                open(item)
            }
        }
    }

    /// PKG-013: these are not the user's films, and the way back.
    private var demoLine: some View {
        HStack(spacing: 24) {
            Text("Demo library")
                .font(.body)
                .foregroundStyle(Theme.Color.textSecondary)
                .accessibilityIdentifier("demo-line")
            Button("Leave the demo") { Task { await browse.leaveDemo() } }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .accessibilityIdentifier("demo-leave")
        }
        .focusSection()
    }

    private func reload() {
        Task { await browse.load() }
    }

    private func open(_ item: TVItem) {
        router.open(.item(id: item.id))
    }

    /// Nothing but the picture stands above the first row, whose cards begin
    /// 512 points from the top of the screen. Not focusable: Down from the
    /// tab bar goes straight to the first card. No service lines here
    /// (BUG-101).
    private var header: some View {
        // An empty library has no picture to make room for (DSN-045).
        Color.clear
            .frame(height: isEmpty ? 20 : max(0, 512 - top - 36 - 28))
            .overlay(alignment: .topLeading) { SpokenHeading(text: "Kinolune", id: AppTab.home.screenID) }
    }
}

/// Message instead of rows (empty library, database error), on a glass plaque.
struct EmptyLibraryNote: View {
    let title: String
    let detail: String
    let id: String
    /// BUG-712: the account comes first, the ways without one below; nil: no buttons.
    var signIn: ((AccountProvider) -> Void)?
    /// BUG-727: the account has a question; nil: no button.
    var openAccount: (() -> Void)?
    /// Where the sources of the library are (DSN-045); nil: no button.
    var openSources: (() -> Void)?
    /// PKG-013: the demo library; nil: no button.
    var openDemo: (() -> Void)?
    /// What the last button says: it does not always read again (BUG-800).
    var refreshTitle: LocalizedStringKey = "Refresh"
    let refresh: () -> Void
    @Namespace private var focusScope

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // TV-008: files may be on their way.
            if openSources != nil { FillCard() }
            Text(title)
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier(id)
            Text(detail)
                .font(.system(size: 29))
                .foregroundStyle(V2.palette.accent2)
                .frame(maxWidth: 1000, alignment: .leading)
            if let openAccount {
                Button("Open account", action: openAccount)
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .accessibilityIdentifier(id + "-account")
                    .focusSection()
                    .padding(.top, 8)
            }
            if let signIn {
                HStack(spacing: 24) {
                    Button("Sign in with Apple") { signIn(.apple) }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .accessibilityIdentifier(id + "-apple")
                        .prefersDefaultFocus(in: focusScope)
                    Button("Sign in with Google") { signIn(.google) }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .accessibilityIdentifier(id + "-google")
                }
                .focusSection()
                .padding(.top, 8)
            }
            HStack(spacing: 24) {
                if let openSources {
                    Button("Add a source", action: openSources)
                        .buttonStyle(PillButtonStyle(kind: signIn == nil ? .primary : .secondary))
                        .accessibilityIdentifier(id + "-sources")
                        .prefersDefaultFocus(signIn == nil, in: focusScope)
                }
                if let openDemo {
                    Button("Try the demo", action: openDemo)
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .accessibilityIdentifier(id + "-demo")
                }
                Button(refreshTitle, action: refresh)
                    .buttonStyle(PillButtonStyle(kind: openSources == nil ? .primary : .secondary))
                    .accessibilityIdentifier(id + "-refresh")
            }
            .focusSection()
            .padding(.top, 8)
        }
        .focusScope(focusScope)
        .padding(48)
        .matte()
        .padding(.top, 40)
    }
}

#Preview {
    HomeView()
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(AppRouter())
        .environmentObject(AccountModel())
}
