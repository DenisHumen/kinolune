// SPDX-License-Identifier: MPL-2.0
// EXT-005: the short lines under a title, in the language of the app.
import Foundation
import WatchRemoteKit

enum CardText {
    /// "1 hr, 12 min": the words of the app, not of the region of the watch.
    static func length(_ ms: Int) -> String {
        Duration.seconds(Double(max(ms, 60000)) / 1000)
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
    }

    /// The time in a player: 22:05, 1:02:03.
    static func clock(_ ms: Int) -> String {
        let d = Duration.seconds(max(0, ms) / 1000)
        return ms >= 3_600_000 ? d.formatted(.time(pattern: .hourMinuteSecond))
            : d.formatted(.time(pattern: .minuteSecond))
    }

    static func season(_ number: Int) -> String {
        number == 0 ? String(localized: "Specials") : String(localized: "Season \(number)")
    }

    static let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
}

extension WatchCard {
    /// "24 min left"; else how long it is.
    var time: String? {
        if let leftMs { return String(localized: "\(CardText.length(leftMs)) left") }
        return durationMs.flatMap { $0 > 0 ? CardText.length($0) : nil }
    }

    /// "Episode 2"; the season only from the second on.
    var place: String? {
        guard kind == .episode, let episode else { return nil }
        guard let season, season > 1 else { return String(localized: "Episode \(episode)") }
        return String(localized: "Season \(season), episode \(episode)")
    }

    /// Under a title that was started: "Episode 2, 24 min left".
    var progressLine: String { Self.line([place, time]) }

    /// Under the title of its page; `play` is what the button starts.
    func pageLine(_ play: WatchCard?) -> String {
        let play = play ?? self
        if play.kind == .episode { return play.progressLine }
        return Self.line([year.map { String($0) }, play.time])
    }

    /// A row of a season: "2. Low Tide".
    var episodeName: String {
        guard let episode else { return name ?? title }
        guard let name, !name.isEmpty else { return String(localized: "Episode \(episode)") }
        return "\(episode). \(name)"
    }

    var episodeLine: String { seen ? String(localized: "Watched") : time ?? "" }

    /// A row of a search.
    var kindLine: String {
        let what: String? = switch kind {
        case .movie: String(localized: "Movie")
        case .show: String(localized: "Show")
        case .episode: place
        }
        return Self.line([what, year.map { String($0) }])
    }

    /// For VoiceOver: a poster has no words of its own.
    var spoken: String { Self.line([title, place ?? year.map { String($0) }]) }

    private static func line(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension WatchRefusal {
    /// The five answers a person can do something about.
    func text(_ device: String) -> String {
        switch self {
        case .noFile: String(localized: "\(device) does not have this file")
        case .cannotOpen: String(localized: "\(device) cannot open the file")
        case .openThere: String(localized: "Open Kinolune on \(device) and choose your profile")
        case .disabled: String(localized: "Control is turned off on \(device)")
        case .silent: String(localized: "\(device) does not answer")
        }
    }
}
