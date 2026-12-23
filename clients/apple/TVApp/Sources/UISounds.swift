// SPDX-License-Identifier: MPL-2.0
// UI-065: soft interface sounds of the tvOS app. The files are synthesised
// by design/sounds/generate.py (nothing recorded or taken from Apple).
//
// - The audio session is `.ambient` with `.mixWithOthers`: the sounds follow
//   the system volume, never duck or stop other audio, and stay silent while
//   the system asks secondary audio to be quiet (another app plays).
// - A screen that plays video holds them off (`holdQuiet()`).
// - Sounds of one gesture (a swipe in the tab bar moves focus and changes
//   the tab) play once, the most telling one; a focus tick plays at most
//   every 70 ms and not right after another sound; three pitches in turn.
// - «Interface Sounds» in Settings (`enabled`, on by default on TV).
import AVFoundation
import SwiftUI
import UIKit

/// What happened in the interface. Mirrors `UiSound` of the Flutter app
/// (clients/flutter/packages/pa_ui_sounds).
enum UISound: String, CaseIterable {
    case focus
    case back
    case select
    case page
    case longPress
    case toggleOn
    case toggleOff
    case error

    /// WAV files in the bundle (variants are played in turn).
    var files: [String] {
        switch self {
        case .focus: ["focus", "focus_2", "focus_3"]
        case .back: ["back"]
        case .select: ["select"]
        case .page: ["page"]
        case .longPress: ["long_press"]
        case .toggleOn: ["toggle_on"]
        case .toggleOff: ["toggle_off"]
        case .error: ["error"]
        }
    }

    /// Of several sounds of one gesture only the highest plays.
    var priority: Int {
        switch self {
        case .focus: 0
        case .back: 1
        case .select: 2
        case .page: 3
        case .longPress: 4
        case .toggleOn, .toggleOff: 5
        case .error: 6
        }
    }

    /// A repeat faster than this is dropped (a held direction).
    var minGap: TimeInterval {
        switch self {
        case .focus: 0.07
        case .back: 0.15
        default: 0.04
        }
    }
}

/// Plays the files; tests record instead.
protocol UISoundsBackend: AnyObject {
    func preload(_ files: [String])
    func play(_ file: String)
}

/// AVAudioPlayer per file, prepared ahead of the first sound.
final class AudioPlayerBackend: UISoundsBackend {
    private var players: [String: AVAudioPlayer] = [:]
    private var sessionReady = false

    func preload(_ files: [String]) {
        prepareSession()
        for file in files where players[file] == nil {
            guard let url = Bundle.main.url(forResource: file, withExtension: "wav"),
                  let player = try? AVAudioPlayer(contentsOf: url)
            else { continue }
            player.prepareToPlay()
            players[file] = player
        }
    }

    func play(_ file: String) {
        prepareSession()
        guard let player = players[file] else { return }
        player.currentTime = 0
        player.play()
    }

    private func prepareSession() {
        guard !sessionReady else { return }
        sessionReady = true
        let session = AVAudioSession.sharedInstance()
        // Ambient: obeys the system volume, mixes with (never ducks) other audio.
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }
}

@MainActor
final class UISounds: ObservableObject {
    static let shared = UISounds()

    static let enabledKey = "ui_sounds"

    /// «Interface Sounds»; on by default on TV.
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            if enabled { preloadIfNeeded() }
        }
    }

    /// True while a video plays in this app (the player wires it).
    var quiet: () -> Bool = { false }

    private let backend: UISoundsBackend
    private let defaults: UserDefaults
    private let clock: () -> TimeInterval
    private let systemQuiet: () -> Bool
    /// Screens with a video that are open now.
    private(set) var holds = 0
    private var loaded = false
    private var pending: [UISound] = []
    private var last: [UISound: TimeInterval] = [:]
    private var lastAny: TimeInterval?
    private var variant = 0
    private var focusObserver: NSObjectProtocol?

    /// How long the sounds of one gesture are gathered before one plays.
    let gather: TimeInterval

    init(
        backend: UISoundsBackend = AudioPlayerBackend(),
        defaults: UserDefaults = .standard,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        systemQuiet: @escaping () -> Bool = {
            AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint
        },
        gather: TimeInterval = 0.03
    ) {
        self.backend = backend
        self.defaults = defaults
        self.clock = clock
        self.systemQuiet = systemQuiet
        self.gather = gather
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// Ticks on every focus move of the system focus engine (UIFocusSystem).
    func observeFocus() {
        guard focusObserver == nil else { return }
        focusObserver = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire(.focus) }
        }
        preloadIfNeeded()
    }

    /// Screens that play video hold the sounds off; call the result on close.
    func holdQuiet() -> () -> Void {
        holds += 1
        var released = false
        return { [weak self] in
            guard !released else { return }
            released = true
            MainActor.assumeIsolated { self?.holds -= 1 }
        }
    }

    private var silent: Bool { !enabled || holds > 0 || quiet() || systemQuiet() }

    /// Asks for `sound`; it plays after the gesture is gathered, if wanted.
    func fire(_ sound: UISound) {
        guard !silent else { return }
        if pending.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + gather) { [weak self] in
                MainActor.assumeIsolated { self?.flush() }
            }
        }
        pending.append(sound)
    }

    /// Plays `sound` at once: the switch of the setting itself.
    func preview(_ sound: UISound) {
        preloadIfNeeded()
        backend.play(sound.files[0])
    }

    /// Plays the gathered sound of the gesture (tests call it directly).
    func flush() {
        guard let first = pending.first else { return }
        let sound = pending.reduce(first) { $1.priority > $0.priority ? $1 : $0 }
        pending.removeAll()
        guard !silent else { return }
        let now = clock()
        if let at = last[sound], now - at < sound.minGap { return }
        if sound == .focus, let any = lastAny, now - any < UISound.focus.minGap { return }
        last[sound] = now
        lastAny = now
        var index = 0
        if sound.files.count > 1 {
            variant = (variant + 1) % sound.files.count
            index = variant
        }
        preloadIfNeeded()
        backend.play(sound.files[index])
    }

    private func preloadIfNeeded() {
        guard enabled, !loaded else { return }
        loaded = true
        backend.preload(UISound.allCases.flatMap(\.files))
    }
}

/// No interface sounds while the view, a video player, is on screen.
private struct QuietInterfaceSounds: ViewModifier {
    @State private var release: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .onAppear { if release == nil { release = UISounds.shared.holdQuiet() } }
            .onDisappear {
                release?()
                release = nil
            }
    }
}

extension View {
    func quietInterfaceSounds() -> some View { modifier(QuietInterfaceSounds()) }
}

/// Select (the clickpad press) anywhere in the window plays the select
/// sound; the press itself goes on to the focused view unchanged.
struct SelectPressSound: UIViewRepresentable {
    func makeUIView(context: Context) -> HookView { HookView() }
    func updateUIView(_ uiView: HookView, context: Context) {}

    final class HookView: UIView, UIGestureRecognizerDelegate {
        private var installed: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let old = installed { old.view?.removeGestureRecognizer(old) }
            installed = nil
            guard let window else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(pressed))
            tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            tap.allowedTouchTypes = []
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            installed = tap
        }

        @objc private func pressed() {
            MainActor.assumeIsolated { UISounds.shared.fire(.select) }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}
