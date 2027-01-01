// SPDX-License-Identifier: MPL-2.0
// TV-009: the panel that Down opens over the picture (01 §2.2): tabs
// Info · Subtitles · Audio · Video in a glass sheet at the bottom; the focus
// engine moves between the tabs and their options (arrows or the
// touchpad), Select picks, Menu or Up from the tabs closes it.
import PACore
import SwiftUI

struct PlayerPanel: View {
    @ObservedObject var model: PlayerModel
    let panel: PlayerModel.Panel
    let palette: RedesignPalette

    static let height: CGFloat = 320
    static let margin: CGFloat = 34
    static let gap: CGFloat = 30
    /// What is left under the tabs.
    static let contentHeight = height - 2 * margin - gap - Look.targetHeight

    private enum Focus: Hashable {
        case tab(PlayerModel.Panel)
        case option(String)
    }

    @FocusState private var focus: Focus?

    var body: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            HStack(spacing: 18) {
                ForEach(PlayerModel.Panel.allCases) { tab in
                    Button {
                        model.panel = tab
                    } label: {
                        Text(title(tab))
                    }
                    .buttonStyle(TabChipStyle(selected: tab == panel))
                    .focused($focus, equals: .tab(tab))
                    .accessibilityIdentifier("player-tab-\(tab.rawValue)")
                    .accessibilityAddTraits(tab == panel ? .isSelected : [])
                }
            }
            .focusSection()
            // Up from an option lands on its own tab, not on the nearest one
            // (BUG-734).
            .defaultFocus($focus, .tab(panel), priority: .userInitiated)
            // Moving along the tabs switches the content, like a tab bar.
            .onChange(of: focus) { _, f in
                if case let .tab(t)? = f, t != model.panel { model.panel = t }
            }
            .onMoveCommand { direction in
                if direction == .up, case .tab? = focus { model.closePanel() }
            }

            ScrollView(.horizontal) {
                HStack(spacing: 18) { content }
                    .frame(height: Self.contentHeight)
            }
            .scrollClipDisabled()
            .focusSection()
        }
        .padding(Self.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .glass(cornerRadius: Look.panelRadius)
        .onAppear { focus = .tab(panel) }
        .onExitCommand { model.closePanel() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player-panel")
    }

    private func title(_ tab: PlayerModel.Panel) -> LocalizedStringKey {
        switch tab {
        case .info: "Info"
        case .subtitles: "Subtitles"
        case .audio: "Audio"
        case .video: "Video"
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch panel {
        case .info: info
        case .subtitles: subtitles
        case .audio: audio
        case .video: video
        }
    }

    /// The title and the episode were on the panel a moment ago: here is what
    /// it does not say.
    private var info: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(technical)
                .font(.system(size: 29))
                .accessibilityIdentifier("player-info-tech")
            if let source = model.target?.sourceName, !source.isEmpty {
                Text("Source: \(source)")
                    .font(.system(size: 25))
                    .opacity(0.8)
            }
        }
        .lineLimit(1)
        .modifier(Plate(lit: focus == .option("info")))
        // Something to focus, so Down from the tabs lands in the panel.
        .focusable()
        .focused($focus, equals: .option("info"))
    }

    private var technical: String {
        var parts: [String] = []
        if let size = model.videoSize { parts.append("\(size.width)×\(size.height)") }
        if let a = model.audioTracks.first(where: { $0.id == model.audioTrack }) {
            parts.append(trackLabel(a))
        }
        parts.append(TimeText.clock(model.durationMs))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var subtitles: some View {
        option("sub-off", String(localized: "Off"), selected: model.subtitleTrack == nil) { model.selectSubtitle(nil) }
        ForEach(model.subtitleTracks, id: \.id) { t in
            option("sub-\(t.id)", trackLabel(t), selected: model.subtitleTrack == t.id) {
                model.selectSubtitle(t.id)
            }
        }
        Divider().frame(height: 60).overlay(palette.edge)
        option("sub-delay-minus", "−0.1 s", selected: false) {
            model.nudgeSubtitleDelay(by: -PlayerModel.subtitleDelayStepMs)
        }
        Text("Delay \(String(format: "%+.1f", Double(model.subtitleDelayMs) / 1000)) s")
            .font(.system(size: 29, weight: .medium).monospacedDigit())
            .foregroundStyle(palette.text)
            .accessibilityIdentifier("player-subtitle-delay")
        option("sub-delay-plus", "+0.1 s", selected: false) {
            model.nudgeSubtitleDelay(by: PlayerModel.subtitleDelayStepMs)
        }
    }

    @ViewBuilder
    private var audio: some View {
        if model.audioTracks.isEmpty {
            Text("No audio tracks")
                .font(.system(size: 29))
                .modifier(Plate(lit: focus == .option("audio-none")))
                .focusable().focused($focus, equals: .option("audio-none"))
        }
        ForEach(model.audioTracks, id: \.id) { t in
            option("audio-\(t.id)", trackLabel(t), selected: model.audioTrack == t.id) {
                model.selectAudio(t.id)
            }
        }
        if let note = model.soundNote {
            Text(note)
                .font(.system(size: 25))
                .foregroundStyle(palette.accent2)
                .accessibilityIdentifier("player-sound-note")
        }
    }

    @ViewBuilder
    private var video: some View {
        ForEach(PlayerModel.rates, id: \.self) { r in
            option("rate-\(r)", r == 1 ? String(localized: "Normal speed") : "\(r.formatted())×", selected: model.rate == r) {
                model.setRate(r)
            }
        }
        if let note = model.pictureNote {
            Text(note)
                .font(.system(size: 25))
                .foregroundStyle(palette.accent2)
                .accessibilityIdentifier("player-picture-note")
        }
    }

    private func option(
        _ id: String, _ label: String, selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if selected { Image(systemName: "checkmark") }
                Text(LocalizedStringKey(label))
            }
        }
        .buttonStyle(OptionChipStyle(selected: selected))
        .focused($focus, equals: .option(id))
        .accessibilityIdentifier("player-option-\(id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func trackLabel(_ t: Track) -> String {
        var parts: [String] = []
        if let title = t.title, !title.isEmpty { parts.append(title) }
        if let lang = t.language, !lang.isEmpty {
            let name = Locale.current.localizedString(forLanguageCode: lang) ?? lang
            if !parts.contains(name) { parts.append(name) }
        }
        if let ch = t.channels, ch > 0 {
            let layout = ch == 1 ? String(localized: "Mono") : ch == 2 ? String(localized: "Stereo") : ch == 6 ? "5.1" : ch == 8 ? "7.1" : "\(ch) ch"
            if !parts.contains(layout) { parts.append(layout) }
        }
        if t.forced { parts.append(String(localized: "Forced")) }
        if parts.isEmpty { parts.append(t.codec?.uppercased() ?? t.id) }
        return parts.joined(separator: " · ")
    }
}

/// Words with the focus that press nothing: the same white as a button, but
/// they do not grow.
private struct Plate: ViewModifier {
    let lit: Bool

    func body(content: Content) -> some View {
        let p = V2.palette
        content
            .foregroundStyle(lit ? p.focusLabel : p.text)
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .background {
                RoundedRectangle(cornerRadius: Look.rowRadius, style: .continuous)
                    .fill(lit ? p.focusFill : p.surfaceRaised.opacity(0))
            }
            .animation(.easeOut(duration: 0.2), value: lit)
    }
}
