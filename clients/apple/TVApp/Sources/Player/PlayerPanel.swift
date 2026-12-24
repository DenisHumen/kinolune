// SPDX-License-Identifier: MPL-2.0
// TV-009: the panel that Down opens over the picture (01 §2.2): tabs
// Info · Subtitles · Audio · Video in a glass sheet at the top; the focus
// engine moves between the tabs and their options (arrows or the
// touchpad), Select picks, Menu or Up from the tabs closes it.
import PACore
import SwiftUI

struct PlayerPanel: View {
    @ObservedObject var model: PlayerModel
    let panel: PlayerModel.Panel
    let palette: RedesignPalette

    private enum Focus: Hashable {
        case tab(PlayerModel.Panel)
        case option(String)
    }

    @FocusState private var focus: Focus?

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 18) {
                ForEach(PlayerModel.Panel.allCases) { tab in
                    Button {
                        model.panel = tab
                    } label: {
                        Text(title(tab))
                    }
                    .buttonStyle(TabChipStyle(selected: tab == panel, palette: palette))
                    .focused($focus, equals: .tab(tab))
                    .accessibilityIdentifier("player-tab-\(tab.rawValue)")
                    .accessibilityAddTraits(tab == panel ? .isSelected : [])
                }
            }
            .focusSection()
            // Moving along the tabs switches the content, like a tab bar.
            .onChange(of: focus) { _, f in
                if case let .tab(t)? = f, t != model.panel { model.panel = t }
            }
            .onMoveCommand { direction in
                if direction == .up, case .tab? = focus { model.closePanel() }
            }

            ScrollView(.horizontal) {
                HStack(spacing: 18) { content }
                    .padding(.vertical, 18)
                    .padding(.horizontal, 6)
            }
            .scrollClipDisabled()
            .focusSection()
        }
        .padding(.horizontal, 44)
        .padding(.vertical, 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(.regular, cornerRadius: 44)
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

    private var info: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let sub = model.subheading {
                Text(sub).font(.system(size: 26, weight: .semibold)).foregroundStyle(palette.accent2)
            }
            Text(model.target?.title ?? "")
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(palette.text)
            Text(technical)
                .font(.system(size: 24))
                .foregroundStyle(palette.textMuted)
                .accessibilityIdentifier("player-info-tech")
            if let source = model.target?.sourceName, !source.isEmpty {
                Text("Source: \(source)")
                    .font(.system(size: 24))
                    .foregroundStyle(palette.textFaint)
            }
        }
        .frame(minWidth: 900, alignment: .leading)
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
            .font(.system(size: 26, weight: .semibold).monospacedDigit())
            .foregroundStyle(palette.text)
            .accessibilityIdentifier("player-subtitle-delay")
        option("sub-delay-plus", "+0.1 s", selected: false) {
            model.nudgeSubtitleDelay(by: PlayerModel.subtitleDelayStepMs)
        }
    }

    @ViewBuilder
    private var audio: some View {
        if model.audioTracks.isEmpty {
            Text("No audio tracks").foregroundStyle(palette.textMuted)
                .focusable().focused($focus, equals: .option("audio-none"))
        }
        ForEach(model.audioTracks, id: \.id) { t in
            option("audio-\(t.id)", trackLabel(t), selected: model.audioTrack == t.id) {
                model.selectAudio(t.id)
            }
        }
        if let note = model.soundNote {
            Text(note)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(palette.textMuted)
                .accessibilityIdentifier("player-sound-note")
        }
    }

    @ViewBuilder
    private var video: some View {
        ForEach(PlayerModel.rates, id: \.self) { r in
            option("rate-\(r)", r == 1 ? String(localized: "Normal speed") : "\(String(format: "%g", r))×", selected: model.rate == r) {
                model.setRate(r)
            }
        }
        if let note = model.pictureNote {
            Text(note)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(palette.textMuted)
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
        .buttonStyle(OptionChipStyle(selected: selected, palette: palette))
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

/// A tab of the panel: a pill; the focused one is filled (focus colours of
/// the palette), the open one has an accent dot.
struct TabChipStyle: ButtonStyle {
    var selected: Bool
    var palette: RedesignPalette

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, selected: selected, palette: palette, tab: true)
    }
}

/// An option of the panel.
struct OptionChipStyle: ButtonStyle {
    var selected: Bool
    var palette: RedesignPalette

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, selected: selected, palette: palette, tab: false)
    }
}

private struct ChipBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let palette: RedesignPalette
    let tab: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.system(size: tab ? 30 : 26, weight: selected ? .bold : .semibold))
            .foregroundStyle(focused ? palette.focusLabel : (selected ? palette.text : palette.textMuted))
            .padding(.horizontal, tab ? 34 : 28)
            .padding(.vertical, tab ? 14 : 16)
            .background {
                Capsule().fill(focused ? palette.focusFill : (selected && !tab ? palette.accent.opacity(0.28) : palette.surfaceRaised.opacity(0.7)))
            }
            .overlay(alignment: .bottom) {
                if tab, selected, !focused {
                    Capsule().fill(palette.accent).frame(width: 28, height: 5).offset(y: 10)
                }
            }
            .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 16, y: 8)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: focused)
    }
}
