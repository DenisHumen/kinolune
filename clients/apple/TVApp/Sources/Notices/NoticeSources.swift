// SPDX-License-Identifier: MPL-2.0
// TV-014: the models of the app feed the banners.
import PACore
import SwiftUI

struct NoticeSources: ViewModifier {
    let feeds: NoticeFeeds
    @ObservedObject var browse: BrowseModel
    @ObservedObject var profiles: ProfileModel
    @ObservedObject var twitch: TwitchModel
    let setup: SetupModel
    @Environment(\.scenePhase) private var scenePhase

    /// How often a signed-in account is asked who is live (the section
    /// itself asks every minute while it is open).
    static let twitchEvery: Duration = .seconds(180)

    func body(content: Content) -> some View {
        content
            .onAppear {
                feeds.start()
                // LIB-030: a repair at launch reads the folders again.
                feeds.onRepairAtLaunch = { [setup] in setup.fillAfterRepair() }
                setup.onPlayingElsewhere = { [feeds, browse] device, id in
                    guard let library = browse.library else { return }
                    Task {
                        let item = await Task.detached { try? library.item(id: id) }.value
                        if let item { feeds.playingElsewhere(device: device, item: item) }
                    }
                }
            }
            // Every load of the lists: a scan, the sync, back in the app.
            .onReceive(browse.$home) { _ in read() }
            .onReceive(twitch.$channels) { channels in
                feeds.channels(twitch.account != nil && !channels.isEmpty ? channels : nil)
            }
            .onChange(of: profiles.gate != nil, initial: true) { _, up in feeds.setMuted(up) }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await twitch.takeShared()
                    try? await Task.sleep(for: Self.twitchEvery)
                    if !Task.isCancelled, twitch.account != nil { await twitch.refresh() }
                }
            }
    }

    private func read() {
        guard let library = browse.library else { return }
        // LIB-030: a repair is told to every profile, a kid's too.
        Task { await feeds.readRepair(from: library) }
        // A kid's profile hears nothing of new titles, as in ADR-0090.
        guard profiles.active?.isKid != true else { return }
        Task {
            let titles = await Task.detached(priority: .utility) { try? library.newest(limit: NoticeFeeds.limit) }.value
            if let titles { feeds.library(titles) }
        }
    }
}
