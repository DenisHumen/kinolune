// SPDX-License-Identifier: MPL-2.0
// TV-014: in-app notice banners (ADR-0252), the queue of ADR-0090 on tvOS:
// one card at the top right over any screen, the player included, that hides
// by itself and never takes the focus.
import SwiftUI
import UIKit

struct Notice: Identifiable, Equatable {
    /// The same id again replaces the waiting or the shown notice.
    var id: String
    var icon: PaIcon
    var title: String
    var detail: String
    /// How long it stays at least; nil: the usual time.
    var seconds: Double? = nil
    /// An answer to what the person has just done: gone sooner.
    var brief = false
}

@MainActor
final class NoticeCenter: ObservableObject {
    static let maxWaiting = 5

    @Published private(set) var current: Notice?
    private(set) var waiting: [Notice] = []
    /// The profile gate is up: nothing about the library is shown over it.
    var muted = false {
        didSet { if muted { clear() } }
    }

    private let seconds: () -> Double
    private let pause: Double
    private var timer: Task<Void, Never>?

    init(
        pause: Double = 0.6,
        seconds: @escaping () -> Double = { UIAccessibility.isVoiceOverRunning ? 24 : 8 }
    ) {
        self.pause = pause
        self.seconds = seconds
    }

    func post(_ notice: Notice) {
        guard !muted else { return }
        if current?.id == notice.id {
            guard current != notice else { return }
            show(notice)
        } else if let i = waiting.firstIndex(where: { $0.id == notice.id }) {
            waiting[i] = notice
        } else {
            waiting.append(notice)
            if waiting.count > Self.maxWaiting { waiting.removeFirst() }
            if timer == nil { next() }
        }
    }

    func clear() {
        timer?.cancel()
        timer = nil
        waiting = []
        current = nil
    }

    private func next() {
        guard !waiting.isEmpty else {
            timer = nil
            return
        }
        show(waiting.removeFirst())
    }

    private func show(_ notice: Notice) {
        current = notice
        UIAccessibility.post(notification: .announcement, argument: notice.title + ". " + notice.detail)
        timer?.cancel()
        let shown = notice.brief && !UIAccessibility.isVoiceOverRunning ? min(3, seconds()) : max(notice.seconds ?? 0, seconds())
        timer = Task { [pause] in
            try? await Task.sleep(for: .seconds(shown))
            guard !Task.isCancelled else { return }
            current = nil
            // The card leaves before the next one comes.
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled else { return }
            next()
        }
    }
}

/// The card, at the top right inside the safe area.
private struct NoticeBanner: View {
    @ObservedObject var center: NoticeCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        ZStack {
            if let notice = center.current {
                HStack(spacing: 24) {
                    notice.icon.image().resizable().scaledToFit()
                        .frame(width: 44, height: 44)
                        .foregroundStyle(p.accent2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(notice.title).font(.system(size: 29, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                        Text(notice.detail).font(.system(size: 25)).foregroundStyle(p.accent2).lineLimit(2)
                    }
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 24)
                .frame(width: 560, alignment: .leading)
                .glass(cornerRadius: Look.panelRadius)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("notice")
                .id(notice.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.horizontal, Theme.safeHorizontal)
        // Under the tab bar, whose last tabs it would cover.
        .padding(.top, 134)
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85), value: center.current)
    }
}

/// A window above the app's: full-screen covers (the players) are above
/// every overlay of the root view. It takes no input and never becomes key,
/// so the focus stays where it was.
@MainActor
final class NoticeWindow {
    private var window: UIWindow?

    private final class Passive: UIWindow {
        override var canBecomeKey: Bool { false }
        override func hitTest(_: CGPoint, with _: UIEvent?) -> UIView? { nil }
    }

    func show(_ center: NoticeCenter) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let made = Passive(windowScene: scene)
        made.windowLevel = .alert
        made.isUserInteractionEnabled = false
        made.backgroundColor = .clear
        let host = UIHostingController(rootView: NoticeBanner(center: center))
        host.view.backgroundColor = .clear
        made.rootViewController = host
        made.isHidden = false
        window = made
    }
}
