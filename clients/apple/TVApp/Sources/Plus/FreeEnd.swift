// SPDX-License-Identifier: MPL-2.0
// SUB-047: Kinolune+ from a gift ends by itself and nobody is charged. Home
// says so a week before, on the last day, or in the week after to who did not
// come that day — the days and the rules of `plus_free_end.dart` (SUB-028).
// It is a notice, not an offer: nothing is sold on the TV.
import SwiftUI

enum FreeEnd {
    enum Stage: String {
        case soon, today, over
    }

    /// Where the last told stage is kept: `<end, Unix ms> <stage>`.
    static let key = "plus.free-end.told"
    static let noticeID = "plus-free-end"
    static let seconds: Double = 12
    private static let week: TimeInterval = 7 * 86400

    static func stage(until: Date, now: Date, calendar: Calendar = .current) -> Stage? {
        if now >= until { return now.timeIntervalSince(until) < week ? .over : nil }
        if now >= calendar.startOfDay(for: until) { return .today }
        return until.timeIntervalSince(now) <= week ? .soon : nil
    }

    static func mark(_ stage: Stage, until: Date) -> String {
        "\(Int64((until.timeIntervalSince1970 * 1000).rounded())) \(stage.rawValue)"
    }

    /// Whether this was told already. The last day and the end are one
    /// occasion: after «today» nothing comes to say that it is over.
    static func told(_ last: String?, _ stage: Stage, until: Date) -> Bool {
        guard let last else { return false }
        if last == mark(stage, until: until) { return true }
        return stage != .soon && (last == mark(.today, until: until) || last == mark(.over, until: until))
    }

    static func notice(_ stage: Stage, until: Date) -> Notice {
        let title = switch stage {
        case .soon: String(localized: "Free Kinolune+ until \(until.formatted(.dateTime.day().month(.wide)))")
        case .today: String(localized: "Last day of free Kinolune+")
        case .over: String(localized: "Free Kinolune+ has ended")
        }
        let detail = stage == .over
            ? String(localized: "Nothing was charged.") : String(localized: "Nothing will be charged.")
        return Notice(id: noticeID, icon: .info, title: title, detail: detail, seconds: seconds)
    }
}

extension NoticeFeeds {
    /// `until` is the end of a gift with nothing bought behind it; the backend
    /// names it only then.
    func freeEnds(_ until: Date?, now: Date = .now, defaults: UserDefaults = .standard) {
        guard !center.muted, let until, let stage = FreeEnd.stage(until: until, now: now),
              !FreeEnd.told(defaults.string(forKey: FreeEnd.key), stage, until: until) else { return }
        defaults.set(FreeEnd.mark(stage, until: until), forKey: FreeEnd.key)
        center.post(FreeEnd.notice(stage, until: until))
    }
}

/// Tells it on Home itself, never over a film or another page.
struct FreeEndTold: ViewModifier {
    let feeds: NoticeFeeds
    @ObservedObject var account: AccountModel
    @ObservedObject var profiles: ProfileModel
    @ObservedObject var router: AppRouter
    @ObservedObject var topShelf: TopShelfModel
    @Environment(\.scenePhase) private var scenePhase

    /// The day changes while Home stays open, too.
    static let every: Duration = .seconds(3600)

    /// The end to speak of here and now.
    private var until: Date? {
        guard scenePhase == .active, account.phase == .signedIn, account.account?.banReason == nil,
              profiles.gate == nil, let active = profiles.active, !active.isKid,
              router.selection == .home, router.stack(of: .home).isEmpty, topShelf.playing == nil
        else { return nil }
        return account.plus.freeUntil
    }

    func body(content: Content) -> some View {
        content.task(id: until) {
            guard let until else { return }
            // After the page is there, and after the gate has let go.
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled {
                feeds.freeEnds(until)
                try? await Task.sleep(for: Self.every)
            }
        }
    }
}
