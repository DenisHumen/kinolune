// SPDX-License-Identifier: MPL-2.0
// UI-040: «Continue Watching» on the home screen: started films and episodes
// with a poster and the watched part. A tap resumes the title in the app.
// UI-078: the same widget on the desktop of a Mac (macos/ContinueWidget).
import SwiftUI
import WidgetKit
import os

#if os(macOS)
import AppKit
private typealias PlatformImage = NSImage
#else
import UIKit
private typealias PlatformImage = UIImage
#endif

struct ContinueWidget: Widget {
  /// `ContinueWidgetBridge.kind` of the app.
  static let kind = "ContinueWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: Self.kind, provider: ContinueProvider()) { entry in
      ContinueView(content: entry.content, sample: entry.sample)
        .containerBackground(Palette.base, for: .widget)
        // The look of the app is dark (DSN-030).
        .environment(\.colorScheme, .dark)
    }
    .configurationDisplayName("Continue Watching")
    .description("Started films and episodes.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}

/// The dark scheme of the palette «onyx» (design/tokens/palettes).
private enum Palette {
  static let base = Color(red: 8 / 255, green: 8 / 255, blue: 10 / 255)
  static let elevated = Color(red: 31 / 255, green: 31 / 255, blue: 33 / 255)
  static let text = Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)
  static let secondary = Color(red: 150 / 255, green: 150 / 255, blue: 156 / 255)
  static let track = text.opacity(0.24)
}

struct ContinueEntry: TimelineEntry {
  var date = Date()
  var content: ContinueContent
  /// Grey cards without words: the gallery before anything is started.
  var sample = false

  static let example = ContinueEntry(
    content: .items(
      (1...ContinueStore.limit).map {
        ContinueSnapshot.Item(id: "\($0)", title: "Kinolune", percent: 20 + $0 * 9)
      }),
    sample: true)
}

struct ContinueProvider: TimelineProvider {
  private static let log = Logger(subsystem: "app.kinolune", category: "continue-widget")

  func placeholder(in context: Context) -> ContinueEntry { .example }

  func getSnapshot(in context: Context, completion: @escaping (ContinueEntry) -> Void) {
    let entry = ContinueEntry(content: .load(.shared()))
    if context.isPreview, entry.content == .empty { return completion(.example) }
    completion(entry)
  }

  /// One entry: the app asks for a new one when the row changes.
  func getTimeline(in context: Context, completion: @escaping (Timeline<ContinueEntry>) -> Void) {
    let content = ContinueContent.load(.shared())
    switch content {
    case .items(let items): Self.log.info("timeline: \(items.count) items")
    case .empty: Self.log.info("timeline: empty")
    case .unavailable: Self.log.info("timeline: no app group")
    }
    completion(Timeline(entries: [ContinueEntry(content: content)], policy: .never))
  }
}

private struct ContinueView: View {
  let content: ContinueContent
  let sample: Bool
  @Environment(\.widgetFamily) private var family

  var body: some View {
    switch content {
    case .items(let items):
      Group {
        switch family {
        case .systemSmall: ContinueSmall(item: items[0]).widgetURL(items[0].link)
        case .systemLarge: ContinueLarge(items: items)
        default: ContinueRow(items: items)
        }
      }
      .redacted(reason: sample ? .placeholder : [])
    case .empty: ContinueNotice(text: "Open Kinolune")
    case .unavailable: ContinueNotice(text: "Not available in this build")
    }
  }
}

/// One short line in place of the cards.
private struct ContinueNotice: View {
  let text: LocalizedStringKey

  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "play.rectangle").font(.title2)
      Text(text).font(.footnote).multilineTextAlignment(.center)
    }
    .foregroundStyle(Palette.secondary)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The title watched last.
private struct ContinueSmall: View {
  let item: ContinueSnapshot.Item

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top) {
        ContinuePoster(name: item.poster)
        Spacer(minLength: 0)
        Image(systemName: "play.fill")
          .font(.footnote)
          .foregroundStyle(Palette.text)
          .widgetAccentable()
      }
      Spacer(minLength: 8)
      Text(item.title)
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Palette.text)
        .lineLimit(1)
      if let code = item.code {
        Text(code).font(.caption2).foregroundStyle(Palette.secondary).lineLimit(1)
      }
      ContinueBar(percent: item.percent).padding(.top, 6)
    }
    .accessibilityElement(children: .ignore)
    .continueLabel(item)
  }
}

private struct ContinueLarge: View {
  let items: [ContinueSnapshot.Item]

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Continue Watching")
        .font(.headline)
        .foregroundStyle(Palette.text)
        .unredacted()
      ContinueRow(items: Array(items.prefix(ContinueRow.columns)))
      ContinueRow(items: Array(items.dropFirst(ContinueRow.columns)))
    }
  }
}

/// Up to four cards; the free places stay free.
private struct ContinueRow: View {
  static let columns = 4
  let items: [ContinueSnapshot.Item]

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      ForEach(0..<Self.columns, id: \.self) { i in
        if i < items.count {
          if let link = items[i].link {
            Link(destination: link) { ContinueTile(item: items[i]) }
          } else {
            ContinueTile(item: items[i])
          }
        } else {
          Color.clear
        }
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
  }
}

private struct ContinueTile: View {
  let item: ContinueSnapshot.Item

  var body: some View {
    VStack(spacing: 5) {
      ContinuePoster(name: item.poster)
      ContinueBar(percent: item.percent)
      Text(item.code ?? item.title)
        .font(.caption2)
        .foregroundStyle(Palette.secondary)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .ignore)
    .continueLabel(item)
  }
}

private struct ContinuePoster: View {
  let name: String?

  var body: some View {
    Color.clear
      .aspectRatio(2 / 3, contentMode: .fit)
      .overlay {
        if let image {
          picture(image)
        } else {
          ZStack {
            Palette.elevated
            Image(systemName: "film").font(.body).foregroundStyle(Palette.secondary)
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private var image: PlatformImage? {
    guard let name, let store = ContinueStore.shared() else { return nil }
    return PlatformImage(contentsOfFile: store.poster(name).path)
  }

  /// A poster keeps its colours on a tinted home screen.
  @ViewBuilder private func picture(_ image: PlatformImage) -> some View {
    if #available(iOS 18.0, macOS 15.0, *) {
      Self.view(image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
    } else {
      Self.view(image).resizable().scaledToFill()
    }
  }

  private static func view(_ image: PlatformImage) -> Image {
    #if os(macOS)
    return Image(nsImage: image)
    #else
    return Image(uiImage: image)
    #endif
  }
}

/// The watched part, as on the cards of the app (KProgressBar).
private struct ContinueBar: View {
  let percent: Int?

  var body: some View {
    GeometryReader { area in
      if let percent {
        ZStack(alignment: .leading) {
          Capsule().fill(Palette.track)
          Capsule().fill(Palette.text)
            .frame(width: max(area.size.width * CGFloat(percent) / 100, area.size.height))
            .widgetAccentable()
        }
      }
    }
    .frame(height: 3)
  }
}

extension ContinueSnapshot.Item {
  /// «S2 · E5» as in the app (`showEpisodeCode`).
  fileprivate var code: String? {
    guard let season, let episode else { return nil }
    return String(localized: "S\(season) · E\(episode)")
  }
}

extension View {
  /// The same words for every size: the title, the episode, the share.
  fileprivate func continueLabel(_ item: ContinueSnapshot.Item) -> some View {
    accessibilityLabel(Text(verbatim: [item.title, item.code].compactMap { $0 }.joined(separator: ", ")))
      .accessibilityValue(Text(verbatim: item.percent.map { "\($0) %" } ?? ""))
  }
}
