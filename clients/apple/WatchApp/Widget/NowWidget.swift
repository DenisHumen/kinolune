// SPDX-License-Identifier: MPL-2.0
// EXT-003: «now playing» on the watch face and in the Smart Stack. It only
// reads the record the app left (WatchNow.swift); a tap opens the remote.
import SwiftUI
import WatchRemoteKit
import WidgetKit

struct NowEntry: TimelineEntry {
    let date: Date
    let face: WatchNowFace

    /// The Smart Stack brings what plays up.
    var relevance: TimelineEntryRelevance? {
        if case .playing = face { return TimelineEntryRelevance(score: 1) }
        return TimelineEntryRelevance(score: 0)
    }
}

struct NowProvider: TimelineProvider {
    func placeholder(in _: Context) -> NowEntry { NowEntry(date: .now, face: .remote) }

    func getSnapshot(in _: Context, completion: @escaping (NowEntry) -> Void) {
        completion(entries()[0])
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<NowEntry>) -> Void) {
        // All of it is known now; the app asks for a new one.
        completion(Timeline(entries: entries(), policy: .never))
    }

    private func entries() -> [NowEntry] {
        let now = Date.now
        guard let record = WatchNowStore.shared.flatMap(WatchNowStore.read) else {
            return [NowEntry(date: now, face: .remote)]
        }
        return record.faces(from: now).map { NowEntry(date: $0.date, face: $0.face) }
    }
}

struct NowView: View {
    @Environment(\.widgetFamily) private var family
    let face: WatchNowFace

    var body: some View {
        content
            .widgetURL(URL(string: "kinolune://remote"))
            .containerBackground(.fill.tertiary, for: .widget)
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryRectangular: rectangular
        case .accessoryCorner: corner
        case .accessoryInline: inline
        default: circular
        }
    }

    // MARK: Families

    @ViewBuilder
    private var rectangular: some View {
        if let now {
            VStack(alignment: .leading, spacing: 2) {
                Text(now.title).font(.headline).lineLimit(1).widgetAccentable()
                HStack(spacing: 4) {
                    if let sign { Image(systemName: sign).imageScale(.small).accessibilityHidden(true) }
                    Text(now.device).lineLimit(1)
                }
                .foregroundStyle(.secondary)
                progress.progressViewStyle(.linear).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .privacySensitive()
        } else {
            Label("Remote", systemImage: Self.remote)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            progress.progressViewStyle(.circular)
            Image(systemName: sign ?? Self.remote).font(.title3).widgetAccentable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Remote")
    }

    @ViewBuilder
    private var corner: some View {
        let image = Image(systemName: sign ?? Self.remote).font(.title2).widgetAccentable()
            .accessibilityLabel("Remote")
        switch face {
        case .playing(_, .some):
            image.widgetLabel { progress }
        case let .playing(now, .none), let .paused(now):
            image.widgetLabel { Text(now.title).privacySensitive() }
        case .title, .remote:
            image.widgetLabel("Remote")
        }
    }

    @ViewBuilder
    private var inline: some View {
        if let now {
            if let sign {
                Label(now.title, systemImage: sign).privacySensitive()
            } else {
                Text(now.title).privacySensitive()
            }
        } else {
            Label("Remote", systemImage: Self.remote)
        }
    }

    // MARK: Parts

    private static let remote = "av.remote"

    private var now: WatchNow? {
        switch face {
        case let .playing(now, _), let .paused(now), let .title(now): now
        case .remote: nil
        }
    }

    private var sign: String? {
        switch face {
        case .playing: "play.fill"
        case .paused: "pause.fill"
        case .title, .remote: nil
        }
    }

    /// Runs by itself while the film does.
    @ViewBuilder
    private var progress: some View {
        switch face {
        case let .playing(_, film?):
            ProgressView(timerInterval: film, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
        case let .paused(now) where now.durationMs > 0:
            ProgressView(value: min(1, max(0, Double(now.positionMs) / Double(now.durationMs))))
        case .playing, .paused, .title, .remote:
            EmptyView()
        }
    }
}

@main
struct NowWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchNowStore.kind, provider: NowProvider()) { NowView(face: $0.face) }
            .configurationDisplayName("Remote")
            .description("Kinolune")
            .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}
