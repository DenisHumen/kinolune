// SPDX-License-Identifier: MPL-2.0
// TV-024: the menu of a title and what it asks. The system draws it: a long
// press on the remote opens it, Back closes it.
import SwiftUI

/// The entries for `item`, as it is on the screen now.
struct MediaMenuItems: View {
    enum Place {
        case card
        /// A card on the page of its show.
        case episode
        /// «…» on the title's own page, beside Play.
        case page
    }

    let item: TVItem
    let place: Place
    /// Its entries follow what was just done.
    @ObservedObject var media: MediaActions
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        if place != .page {
            Button { media.play(item) } label: {
                label(item.isStarted ? "Resume" : "Play", .play)
            }
            if item.isStarted {
                Button { media.play(item, startAt: 0) } label: { label("From the beginning", .refresh) }
            }
        }
        if place == .card, item.kind == .episode, let showID = item.showID {
            Button { router.open(.season(showID: showID, number: item.season ?? 1)) } label: {
                label("Go to Show", .tvShow)
            }
        }
        if media.canChange {
            if place != .episode {
                Button { media.toggleFavorite(item) } label: {
                    media.isFavorite(item) ? label("Remove from Favorites", .remove) : label("Add to Favorites", .favorite)
                }
            }
            // Up Next is not watched yet: its mark is one press away.
            Button { media.setWatched(item, !item.watched) } label: {
                item.watched ? label("Mark as Unwatched", .history) : label("Mark as Watched", .check)
            }
            if place == .episode {
                Button { media.setWatched(.previous, of: item) } label: { label("Mark Previous as Watched", .previous) }
                Button { media.setWatched(.season, of: item) } label: { label("Mark Season as Watched", .list) }
            }
            if place == .card, media.continued(item) != nil {
                Button { media.hide(item) } label: { label("Hide from Continue Watching", .hidden) }
            }
        }
        if media.canDelete {
            Button { media.fix(item) } label: { label("Fix Match", .search) }
            Button(role: .destructive) { media.delete(item) } label: { label("Delete", .delete) }
        }
    }

    private func label(_ title: LocalizedStringKey, _ icon: PaIcon) -> some View {
        Label { Text(title) } icon: { icon.image() }
    }
}

private struct MediaMenu: ViewModifier {
    let item: TVItem
    let place: MediaMenuItems.Place
    @Environment(\.mediaActions) private var media

    @ViewBuilder
    func body(content: Content) -> some View {
        if let media, item.kind != .track {
            content.modifier(OpenMenu(item: item, place: place, media: media))
        } else {
            content
        }
    }
}

/// The system keeps the entries it was given: they are given anew when
/// something changes.
private struct OpenMenu: ViewModifier {
    let item: TVItem
    let place: MediaMenuItems.Place
    @ObservedObject var media: MediaActions

    func body(content: Content) -> some View {
        content.contextMenu { MediaMenuItems(item: item, place: place, media: media) }
    }
}

extension View {
    /// A long press on the card opens the menu of its title.
    func mediaMenu(_ item: TVItem, _ place: MediaMenuItems.Place = .card) -> some View {
        modifier(MediaMenu(item: item, place: place))
    }
}

/// On the tabs: the questions of the menu.
struct MediaActionsHost: ViewModifier {
    @ObservedObject var media: MediaActions

    func body(content: Content) -> some View {
        content
            .alert(
                media.question?.title ?? "",
                isPresented: Binding(get: { media.question != nil }, set: { if !$0 { media.dismiss() } }),
                presenting: media.question
            ) { question in
                switch question.kind {
                case .delete:
                    Button("Move to Trash") { media.confirm(permanent: false) }
                    Button("Delete Permanently", role: .destructive) { media.confirm(permanent: true) }
                    Button("Cancel", role: .cancel) {}
                case .forget:
                    Button("Remove from Library") { media.confirm(permanent: false) }
                    Button("Cancel", role: .cancel) {}
                case .refused:
                    Button("OK", role: .cancel) {}
                }
            } message: { question in
                Text(question.text)
            }
            .fullScreenCover(isPresented: Binding(
                get: { media.owner != nil }, set: { if !$0 { media.cancelSignIn() } }
            )) {
                if let owner = media.owner { OwnerSheet(media: media, owner: owner) }
            }
            .fullScreenCover(isPresented: Binding(
                get: { media.fixing != nil }, set: { if !$0 { media.closeFix() } }
            )) {
                if let fix = media.fixing { FixSheet(media: media, fix: fix) }
            }
    }
}

/// The owner's name and password, once until the app ends.
private struct OwnerSheet: View {
    let media: MediaActions
    let owner: MediaActions.Owner
    @State private var name = ""
    @State private var password = ""

    private var ready: Bool { !name.isEmpty && !password.isEmpty && !owner.checking }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Only the owner of the server can delete from it.")
                .font(.system(size: 38, weight: .bold))
                .foregroundStyle(V2.palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("owner-title")
            if owner.checking || owner.refused {
                Text(owner.checking ? "Checking…" : "The server did not accept the username or the password.")
                    .font(.system(size: 26))
                    .foregroundStyle(V2.palette.accent2)
                    .accessibilityIdentifier("owner-note")
            }
            TextField("Username", text: $name)
                .textContentType(.username)
                .autocorrectionDisabled()
                .accessibilityIdentifier("owner-name")
            SecureField("Password", text: $password)
                .textContentType(.password)
                .accessibilityIdentifier("owner-password")
            HStack(spacing: 24) {
                Button("Continue") { media.signIn(name: name, password: password) }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .disabled(!ready)
                    .accessibilityIdentifier("owner-continue")
                Button("Cancel", role: .cancel) { media.cancelSignIn() }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("owner-cancel")
            }
            .focusSection()
        }
        .padding(56)
        .frame(maxWidth: 1200, alignment: .leading)
        .glass(.thick)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(V2.palette.bg.opacity(0.7).ignoresSafeArea())
    }
}

/// Reads a screen again after something was done from a menu, if the screen
/// has lists of its own.
struct AfterMediaAction: ViewModifier {
    @Environment(\.mediaActions) private var media
    let read: () async -> Void
    @State private var shown = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if let media {
            content
                .onAppear { shown = true }
                .onDisappear { shown = false }
                .onReceive(media.$changes.dropFirst()) { _ in
                    if shown { Task { await read() } }
                }
        } else {
            content
        }
    }
}
