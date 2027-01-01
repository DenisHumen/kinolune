// SPDX-License-Identifier: MPL-2.0
// TV-006: destination of an AppRoute. TV-007: Detail of an item; a season
// route opens the show's Detail with that season selected. TV-011: Status.
// TV-008/TV-009: Sources.
import SwiftUI

struct RouteView: View {
    let route: AppRoute
    @EnvironmentObject private var browse: BrowseModel

    var body: some View {
        switch route {
        case let .item(id):
            ItemDetailView(id: id)
        case let .season(showID, number):
            ItemDetailView(id: showID, initialSeason: number)
        case .status:
            StatusView()
        case .privacy:
            PrivacyPolicyView()
        case .licences:
            LicencesView()
        case let .licence(id):
            LicenceTextView(id: id)
        case .sources:
            SourcesView(library: browse.ownPlayback)
        case .account:
            AccountView()
        case .setup:
            SetupView()
        case .addSource:
            AddSourceView()
        case let .album(key):
            AlbumPage(key: key)
        case let .artist(key):
            ArtistPage(key: key)
        case let .mix(key):
            MixPage(key: key)
        case let .playlist(id):
            PlaylistPage(id: id)
        case let .twitchChannel(channel):
            TwitchChannelPage(channel: channel)
        case .twitchSearch:
            TwitchSearchPage()
        }
    }
}
