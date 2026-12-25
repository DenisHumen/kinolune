// SPDX-License-Identifier: MPL-2.0
// UI-050: the remote in the Dynamic Island and on the Lock Screen. On the
// left what plays, its timeline and the transport; on the right the arrows
// with OK, then volume and Back. A tap elsewhere opens the remote in the app.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Every widget of the app is in this one extension (ADR-NNNN).
@main
struct RemoteActivityBundle: WidgetBundle {
  var body: some Widget {
    RemoteActivityWidget()
    ContinueWidget()
    if #available(iOS 18.0, *) { ContinueControl() }
  }
}

struct RemoteActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: RemoteActivityAttributes.self) { context in
      VStack(spacing: 8) {
        HStack {
          DeviceName(state: context.state)
          Spacer()
          Corner(device: context.attributes.deviceID, state: context.state)
        }
        Remote(device: context.attributes.deviceID, state: context.state)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .foregroundStyle(.white)
      .activityBackgroundTint(.black.opacity(0.75))
      .activitySystemActionForegroundColor(.white)
      .widgetURL(Self.link(context.attributes.deviceID))
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          DeviceName(state: context.state).padding(.leading, 6)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Corner(device: context.attributes.deviceID, state: context.state).padding(.trailing, 6)
        }
        DynamicIslandExpandedRegion(.bottom) {
          // Clear of the round corners.
          Remote(device: context.attributes.deviceID, state: context.state)
            .padding(.horizontal, 5)
        }
      } compactLeading: {
        Poster(state: context.state, width: 17)
      } compactTrailing: {
        Image(systemName: context.state.playing ? "play.fill" : "pause.fill")
          .font(.caption)
          .accessibilityLabel(context.state.playing ? Text("Playing") : Text("Paused"))
      } minimal: {
        Image(systemName: context.state.playing ? "play.tv.fill" : "tv")
          .font(.caption2)
      }
      .widgetURL(Self.link(context.attributes.deviceID))
    }
  }

  /// The full remote in the app (lib/platform/app_links.dart).
  static func link(_ device: String) -> URL? {
    var parts = URLComponents()
    parts.scheme = "kinolune"
    parts.host = "remote"
    parts.path = "/" + device
    return parts.url
  }
}

private struct DeviceName: View {
  let state: RemoteActivityAttributes.ContentState

  var body: some View {
    Label {
      Text(state.name).lineLimit(1)
    } icon: {
      Image(systemName: "tv")
    }
    .font(.caption.weight(.semibold))
    .foregroundStyle(.white.opacity(0.85))
  }
}

/// Home there, and the full remote here.
private struct Corner: View {
  let device: String
  let state: RemoteActivityAttributes.ContentState

  var body: some View {
    HStack(spacing: 14) {
      if state.pad {
        Button(intent: RemoteKeyIntent(device: device, key: "home")) {
          Image(systemName: "house")
        }
        .accessibilityLabel(Text("Home on that device"))
      }
      if let url = RemoteActivityWidget.link(device) {
        Link(destination: url) {
          Image(systemName: "arrow.up.left.and.arrow.down.right")
        }
        .accessibilityLabel(Text("Open the remote"))
      }
    }
    .buttonStyle(.plain)
    .font(.footnote.weight(.semibold))
  }
}

private struct Poster: View {
  let state: RemoteActivityAttributes.ContentState
  let width: CGFloat

  var body: some View {
    Group {
      if let art = state.art, let image = UIImage(data: art) {
        Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
      } else {
        ZStack {
          Color.white.opacity(0.14)
          Image(systemName: "film").font(.system(size: width * 0.5))
        }
      }
    }
    .frame(width: width, height: width * 1.4)
    .clipShape(RoundedRectangle(cornerRadius: width * 0.18, style: .continuous))
    .accessibilityHidden(true)
  }
}

private struct Remote: View {
  let device: String
  let state: RemoteActivityAttributes.ContentState

  var body: some View {
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 8) {
          Poster(state: state, width: 28)
          VStack(alignment: .leading, spacing: 1) {
            Text(state.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            if let subtitle = state.subtitle {
              Text(subtitle).font(.caption2).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
          }
        }
        Timeline(state: state)
        HStack(spacing: 0) {
          key("skip-back", "gobackward.10", "Back 10 seconds", size: 17)
          key(
            state.playing ? "pause" : "play", state.playing ? "pause.fill" : "play.fill",
            state.playing ? "Pause" : "Play", size: 22)
          key("skip-forward", "goforward.10", "Forward 10 seconds", size: 17)
        }
      }
      if state.pad { Pad(device: device) }
      VStack(spacing: 5) {
        round("volumeUp", "plus", "Volume up")
        round("back", "arrow.left", "Back")
        round("volumeDown", "minus", "Volume down")
      }
    }
    .buttonStyle(.plain)
  }

  private func key(_ key: String, _ icon: String, _ label: LocalizedStringKey, size: CGFloat) -> some View {
    Button(intent: RemoteKeyIntent(device: device, key: key)) {
      Image(systemName: icon)
        .font(.system(size: size, weight: .semibold))
        .frame(maxWidth: .infinity, minHeight: 30)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(Text(label))
  }

  private func round(_ key: String, _ icon: String, _ label: LocalizedStringKey) -> some View {
    Button(intent: RemoteKeyIntent(device: device, key: key)) {
      Image(systemName: icon)
        .font(.system(size: 13, weight: .bold))
        .frame(width: 29, height: 29)
        .background(.white.opacity(0.16), in: Circle())
    }
    .accessibilityLabel(Text(label))
  }
}

/// Elapsed, the line, remaining. While it plays the system runs them.
private struct Timeline: View {
  let state: RemoteActivityAttributes.ContentState

  var body: some View {
    HStack(spacing: 6) {
      if state.playing, let span = state.span {
        Text(timerInterval: span, countsDown: false)
          .frame(width: 46, alignment: .leading)
        ProgressView(timerInterval: span, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
          .tint(.white)
        Text("-\(Text(timerInterval: span, countsDown: true))")
          .multilineTextAlignment(.trailing)
          .frame(width: 50, alignment: .trailing)
      } else {
        Text(Self.clock(state.positionMs))
        ProgressView(
          value: Double(min(state.positionMs, state.durationMs)), total: Double(max(state.durationMs, 1))
        )
        .tint(.white)
        if state.durationMs > 0 {
          Text("-" + Self.clock(max(state.durationMs - state.positionMs, 0)))
        }
      }
    }
    .font(.caption2.weight(.medium).monospacedDigit())
    .lineLimit(1)
  }

  static func clock(_ ms: Int) -> String {
    let s = ms / 1000
    return s >= 3600
      ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
      : String(format: "%d:%02d", s / 60, s % 60)
  }
}

/// Four arrows around OK.
private struct Pad: View {
  let device: String
  private let size: CGFloat = 102

  var body: some View {
    ZStack {
      Circle().fill(.white.opacity(0.14))
      arrow("up", "chevron.up", "Up", .top)
      arrow("down", "chevron.down", "Down", .bottom)
      arrow("left", "chevron.left", "Left", .leading)
      arrow("right", "chevron.right", "Right", .trailing)
      Button(intent: RemoteKeyIntent(device: device, key: "ok")) {
        Circle().fill(.white.opacity(0.42)).frame(width: 40, height: 40)
      }
      .accessibilityLabel(Text("OK"))
    }
    .frame(width: size, height: size)
  }

  private func arrow(_ key: String, _ icon: String, _ label: LocalizedStringKey, _ edge: Alignment) -> some View {
    Button(intent: RemoteKeyIntent(device: device, key: key)) {
      Image(systemName: icon)
        .font(.system(size: 13, weight: .bold))
        .frame(width: 32, height: 32)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(Text(label))
    .frame(width: size, height: size, alignment: edge)
  }
}
