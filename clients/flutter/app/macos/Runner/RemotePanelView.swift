// SPDX-License-Identifier: MPL-2.0
// UI-051: how the remote looks: one black panel, as the player's bar and the
// Dynamic Island on an iPhone.
import SwiftUI

struct RemotePanelView: View {
  @ObservedObject var model: RemotePanelModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let ear: CGFloat = 40

  static func size(open: Bool, notch: CGSize?) -> CGSize {
    guard let notch else { return CGSize(width: 500, height: 176) }
    return open
      ? CGSize(width: max(500, notch.width + 2 * ear), height: 176 + notch.height - 8)
      : CGSize(width: notch.width + 2 * ear, height: notch.height)
  }

  var body: some View {
    let size = Self.size(open: model.open, notch: model.notch)
    ZStack(alignment: .top) {
      if let shown = model.shown {
        if model.open {
          RemoteControls(model: model, shown: shown)
            .padding(.top, model.notch.map { $0.height - 8 } ?? 0)
            .transition(.opacity)
        } else {
          ears(shown)
        }
      }
    }
    .frame(width: size.width, height: size.height, alignment: .top)
    .background(Color.black)
    .clipShape(PanelShape(top: model.notch == nil ? 22 : 0, bottom: model.open ? 26 : 11))
    .overlay(
      PanelShape(top: model.notch == nil ? 22 : 0, bottom: model.open ? 26 : 11)
        .stroke(Color.white.opacity(model.notch == nil ? 0.14 : 0), lineWidth: 1)
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84), value: model.open)
    .environment(\.colorScheme, .dark)
  }

  /// Folded: the poster left of the notch, playing or paused right of it.
  private func ears(_ shown: RemoteShown) -> some View {
    HStack {
      PanelPoster(image: model.art, width: 15).frame(width: Self.ear)
      Spacer()
      Image(systemName: shown.playing ? "play.fill" : "pause.fill")
        .font(.system(size: 11, weight: .bold))
        .foregroundColor(.white.opacity(0.85))
        .frame(width: Self.ear)
    }
    .frame(maxHeight: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(shown.title)
  }
}

private struct PanelShape: Shape {
  var top: CGFloat
  var bottom: CGFloat
  var animatableData: CGFloat {
    get { bottom }
    set { bottom = newValue }
  }

  func path(in r: CGRect) -> Path {
    var p = Path()
    p.move(to: CGPoint(x: r.minX, y: r.midY))
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.midX, y: r.minY), radius: top)
    p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.midY), radius: top)
    p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.midX, y: r.maxY), radius: bottom)
    p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.midY), radius: bottom)
    p.closeSubpath()
    return p
  }
}

private struct PanelPoster: View {
  let image: NSImage?
  let width: CGFloat

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
      } else {
        ZStack {
          Color.white.opacity(0.14)
          Image(systemName: "film").font(.system(size: width * 0.5)).foregroundColor(.white.opacity(0.7))
        }
      }
    }
    .frame(width: width, height: width * 1.45)
    .clipShape(RoundedRectangle(cornerRadius: width * 0.16, style: .continuous))
    .accessibilityHidden(true)
  }
}

private struct RemoteControls: View {
  @ObservedObject var model: RemotePanelModel
  let shown: RemoteShown

  var body: some View {
    VStack(spacing: 8) {
      header
      HStack(spacing: 22) {
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 12) {
            PanelPoster(image: model.art, width: 38)
            VStack(alignment: .leading, spacing: 3) {
              Text(shown.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
              if let subtitle = shown.subtitle {
                Text(subtitle).font(.system(size: 12)).foregroundColor(.white.opacity(0.6)).lineLimit(1)
              }
            }
          }
          PanelTimeline(shown: shown) { model.press("seek", $0) }
          HStack(spacing: 26) {
            glyph("gobackward.10", "skip-back", size: 18)
            glyph(shown.playing ? "pause.fill" : "play.fill", shown.playing ? "pause" : "play", size: 25)
            glyph("goforward.10", "skip-forward", size: 18)
          }
          .frame(maxWidth: .infinity)
        }
        if shown.pad { PanelPad(model: model) }
        VStack(spacing: 8) {
          KeyButton(icon: "plus", label: model.label("volumeUp"), size: 34) { model.press("volumeUp", nil) }
          KeyButton(icon: "arrow.left", label: model.label("back"), size: 34, repeats: false) {
            model.press("back", nil)
          }
          KeyButton(icon: "minus", label: model.label("volumeDown"), size: 34) { model.press("volumeDown", nil) }
        }
      }
    }
    .padding(.horizontal, 20)
    .padding(.top, 12)
    .foregroundColor(.white)
  }

  private var header: some View {
    HStack(spacing: 14) {
      if shown.others.isEmpty {
        deviceName
      } else {
        Menu {
          ForEach(shown.others) { other in
            Button(other.name) { model.select(other.id) }
          }
        } label: {
          deviceName
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(model.label("devices"))
      }
      Spacer()
      if shown.pad { glyph("house", "home", size: 13) }
      Button(action: model.openApp) {
        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .semibold))
      }
      .buttonStyle(.plain)
      .help(model.label("open"))
      .accessibilityLabel(model.label("open"))
    }
  }

  private var deviceName: some View {
    HStack(spacing: 6) {
      Image(systemName: "tv").font(.system(size: 11, weight: .semibold))
      Text(shown.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
    }
    .foregroundColor(.white.opacity(0.85))
  }

  private func glyph(_ icon: String, _ key: String, size: CGFloat) -> some View {
    Button { model.press(key, nil) } label: {
      Image(systemName: icon)
        .font(.system(size: size, weight: .semibold))
        .frame(minWidth: size + 8, minHeight: size + 6)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(model.label(key))
    .accessibilityLabel(model.label(key))
  }
}

/// Elapsed, the line with a pill, remaining; a drag seeks.
private struct PanelTimeline: View {
  let shown: RemoteShown
  let seek: (Int) -> Void
  @State private var drag: Double?

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let dur = shown.durationMs
      let at = drag.map { Int($0 * Double(dur)) } ?? shown.position(context.date)
      HStack(spacing: 8) {
        Text(Self.clock(at)).frame(width: 46, alignment: .leading)
        GeometryReader { box in
          let w = box.size.width
          let x = dur > 0 ? w * CGFloat(at) / CGFloat(dur) : 0
          ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.24)).frame(height: 5)
            Capsule().fill(Color.white).frame(width: max(x, 5), height: 5)
            Capsule().fill(Color.white).frame(width: 15, height: 10)
              .offset(x: min(max(x - 7.5, 0), w - 15))
          }
          .frame(maxHeight: .infinity)
          .contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 0)
              .onChanged { if dur > 0 { drag = min(max($0.location.x / w, 0), 1) } }
              .onEnded { _ in
                if let drag { seek(Int(drag * Double(dur))) }
                drag = nil
              })
        }
        .frame(height: 18)
        Text(dur > 0 ? "-" + Self.clock(dur - at) : "").frame(width: 52, alignment: .trailing)
      }
      .font(.system(size: 11, weight: .medium).monospacedDigit())
      .accessibilityElement(children: .ignore)
      .accessibilityValue("\(Self.clock(at)) / \(Self.clock(dur))")
    }
  }

  static func clock(_ ms: Int) -> String {
    let s = max(ms, 0) / 1000
    return s >= 3600
      ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
      : String(format: "%d:%02d", s / 60, s % 60)
  }
}

/// Four arrows around OK.
private struct PanelPad: View {
  let model: RemotePanelModel
  private let size: CGFloat = 122

  var body: some View {
    ZStack {
      Circle().fill(Color.white.opacity(0.1))
      arrow("up", .top)
      arrow("down", .bottom)
      arrow("left", .leading)
      arrow("right", .trailing)
      KeyButton(icon: nil, label: model.label("ok"), size: 46, fill: 0.36, repeats: false) {
        model.press("ok", nil)
      }
    }
    .frame(width: size, height: size)
  }

  private func arrow(_ key: String, _ edge: Alignment) -> some View {
    KeyButton(icon: "chevron.\(key)", label: model.label(key), size: 38, fill: 0) { model.press(key, nil) }
      .frame(width: size, height: size, alignment: edge)
  }
}

/// A round key: works on press and goes on while it is held.
private struct KeyButton: View {
  let icon: String?
  let label: String
  var size: CGFloat
  var fill = 0.1
  var repeats = true
  let press: () -> Void
  @State private var down = false
  @State private var hold: Timer?

  var body: some View {
    ZStack {
      Circle().fill(Color.white.opacity(down ? fill + 0.16 : fill))
      if let icon { Image(systemName: icon).font(.system(size: 14, weight: .bold)) }
    }
    .frame(width: size, height: size)
    .contentShape(Circle())
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { _ in
          guard !down else { return }
          down = true
          press()
          guard repeats else { return }
          let start = Date()
          hold = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { _ in
            if Date().timeIntervalSince(start) > 0.45 { press() }
          }
        }
        .onEnded { _ in release() })
    .onDisappear(perform: release)
    .help(label)
    .accessibilityElement()
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(label)
    .accessibilityAction(.default, press)
  }

  private func release() {
    down = false
    hold?.invalidate()
    hold = nil
  }
}
