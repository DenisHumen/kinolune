// SPDX-License-Identifier: MPL-2.0
// EXT-005: the titles of FixtureLink. All of them are invented, and their
// pictures are simple scenes drawn here: no file of a real film.
#if DEBUG
import Foundation
import UIKit
import WatchRemoteKit

enum FixtureLibrary {
    static let scope = "00000000000000f0"
    static let query = say("lights", "огни", "вогні")

    // MARK: Titles

    /// Episode 2 of a show, begun: what "Continue" shows.
    static let harbor = WatchCard(
        id: "e2", kind: .episode, title: harborName, name: names[1], season: 1, episode: 2, percent: 46,
        leftMs: 24 * minute, durationMs: 45 * minute, art: key(.harbor, .poster), wide: key(.harbor, .wide))
    static let dunes = WatchCard(
        id: "m1", kind: .movie, title: say("Salt Wind", "Солёный ветер", "Солоний вітер"), year: 2021, percent: 38,
        leftMs: 72 * minute, durationMs: 116 * minute, art: key(.dunes, .poster), wide: key(.dunes, .wide))
    static let train = WatchCard(
        id: "m2", kind: .movie, title: say("Night Express Lights", "Огни экспресса", "Вогні експреса"), year: 2018,
        durationMs: 104 * minute, art: key(.train, .poster), wide: key(.train, .wide))
    static let forest = WatchCard(
        id: "m3", kind: .movie, title: say("Quiet Forest", "Тихий лес", "Тихий ліс"), year: 2023,
        durationMs: 98 * minute, art: key(.forest, .poster), wide: key(.forest, .wide))
    static let show = WatchCard(
        id: "s1", kind: .show, title: harborName, year: 2022, art: key(.harbor, .poster), wide: key(.harbor, .wide))

    private static let harborName = say("Harbor Lights", "Огни гавани", "Вогні гавані")
    private static let names = [
        say("The Lighthouse", "Маяк", "Маяк"), say("Low Tide", "Отлив", "Відплив"),
        say("High Water", "Большая вода", "Велика вода"), say("Fog", "Туман", "Туман"),
        say("The Long Way Home", "Долгая дорога домой", "Довга дорога додому"),
    ]
    private static let minute = 60000

    static func episodeName(_ number: Int) -> String { "\(number). \(names[number - 1])" }

    private static func episodes(_ season: Int) -> [WatchCard] {
        if season == 1 {
            return names.indices.map { i in
                if i == 1 { return harbor }
                let scene = Scene.allCases[i % Scene.allCases.count]
                return WatchCard(
                    id: "e\(i + 1)", kind: .episode, title: harborName, name: names[i], season: 1, episode: i + 1,
                    durationMs: (45 + 3 * i) * minute, seen: i == 0, art: key(.harbor, .poster),
                    wide: key(scene, .wide))
            }
        }
        // Not recognised yet: numbers instead of names.
        return (1...6).map { n in
            WatchCard(
                id: "e\(season * 100 + n)", kind: .episode, title: harborName, season: season, episode: n,
                durationMs: 45 * minute, art: key(.harbor, .poster), wide: key(.harbor, .wide))
        }
    }

    // MARK: Devices

    static let tv = WatchDevice(id: "tv", name: say("Living Room", "Гостиная", "Вітальня"), kind: .tv, plays: false)
    static let devices = [
        tv,
        WatchDevice(id: "pc", name: say("Desk", "Рабочий стол", "Робочий стіл"), kind: .desktop, plays: false),
        WatchDevice(id: "pad", name: "iPad", kind: .tablet, plays: false),
    ]

    static func player(on device: WatchDevice) -> WatchPlayer {
        WatchPlayer(
            device: device.id, name: device.name, title: harborName, subtitle: episodeName(2),
            positionMs: 1_325_000, durationMs: 2_820_000, volume: 60, hasNext: true)
    }

    // MARK: Pages

    /// Nil: gone.
    static func page(_ request: WatchRequest, _ fixture: Fixture) -> WatchPage? {
        switch request {
        case .home:
            let bare = fixture == .empty
            return .home(WatchHome(
                scope: scope, keep: false, sections: bare ? [] : WatchList.allCases, search: !bare,
                continuing: bare || fixture == .menu ? [] : [harbor, dunes]))
        case let .list(list, _):
            let all: [WatchCard] = switch list {
            case .movies: [dunes, train, forest]
            case .shows: [show]
            case .recent: [forest, show, train, dunes]
            case .favorites: fixture == .nothing ? [] : [show, train]
            }
            return items(all.map { listed($0) })
        case let .title(id):
            if id.hasPrefix("m") {
                guard let card = [dunes, train, forest].first(where: { $0.id == id }) else { return nil }
                return .title(WatchTitle(card: card, play: card))
            }
            let play = episodes(1).first { $0.id == id } ?? harbor
            return .title(WatchTitle(card: show, play: play, seasons: [
                WatchSeason(number: 1, count: names.count), WatchSeason(number: 2, count: 6),
                WatchSeason(number: 0, count: 6),
            ]))
        case let .episodes(_, season, _):
            return items(episodes(season))
        case .search:
            return items(fixture == .searchNone ? [] : [listed(show), listed(train)])
        case let .art(asks, shape, _):
            let known = fixture == .tiles ? [] : asks
            return .art(WatchArtPage(
                art: Dictionary(known.map { ($0.key, picture($0.key, shape)) }) { a, _ in a },
                none: fixture == .tiles ? asks.map(\.key) : []))
        case .devices:
            if fixture == .alone { return .devices(WatchDevices(devices: [])) }
            var all = devices
            all[1].plays = true
            if fixture == .devicesAway {
                let name = say("Summer House", "Дача", "Дача")
                all.append(WatchDevice(id: "far", name: name, kind: .tv, plays: false, away: true))
            }
            return .devices(WatchDevices(devices: all, chosen: tv.id))
        case .refresh, .key, .select, .start:
            return nil
        }
    }

    private static func items(_ all: [WatchCard]) -> WatchPage {
        .items(WatchItems(items: all, offset: 0, total: all.count))
    }

    /// Lists come without progress.
    private static func listed(_ card: WatchCard) -> WatchCard {
        var card = card
        (card.percent, card.leftMs) = (nil, nil)
        return card
    }

    private static func say(_ en: String, _ ru: String, _ uk: String) -> String {
        switch Bundle.main.preferredLocalizations.first {
        case "ru": ru
        case "uk": uk
        default: en
        }
    }

    // MARK: Pictures

    enum Scene: Int, CaseIterable { case harbor, dunes, train, forest }

    /// 16 hex digits as on the wire: the last one is the scene.
    static func key(_ scene: Scene, _ shape: WatchShape) -> String {
        "0000000000000" + (shape == .poster ? "00" : "10") + "\(scene.rawValue)"
    }

    private static func picture(_ key: String, _ shape: WatchShape) -> Data {
        let scene = key.last.flatMap { Int(String($0)) }.flatMap(Scene.init(rawValue:)) ?? .harbor
        let width = CGFloat(shape.width)
        let size = CGSize(width: width, height: shape == .poster ? width * 1.5 : width * 9 / 16)
        UIGraphicsBeginImageContextWithOptions(size, true, 1)
        defer { UIGraphicsEndImageContext() }
        for layer in scene.layers { layer.draw(in: size) }
        return UIGraphicsGetImageFromCurrentImageContext()?.jpegData(compressionQuality: 0.5) ?? Data()
    }
}

/// A flat shape; places are parts of the picture, 0 at the top.
private enum Layer {
    case band(Double, Int)
    /// The middle and the radius in parts of the shorter side.
    case sun(Double, Double, Double, Int)
    /// Heights from left to right: soft hills or sharp peaks.
    case hills([Double], Int)
    case peaks([Double], Int)

    func draw(in size: CGSize) {
        func fill(_ hex: Int) {
            UIColor(
                red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1
            ).setFill()
        }
        switch self {
        case let .band(top, color):
            fill(color)
            UIRectFill(CGRect(x: 0, y: size.height * top, width: size.width, height: size.height * (1 - top)))
        case let .sun(x, y, radius, color):
            fill(color)
            let r = min(size.width, size.height) * radius
            UIBezierPath(ovalIn: CGRect(
                x: size.width * x - r, y: size.height * y - r, width: 2 * r, height: 2 * r)).fill()
        case let .hills(tops, color):
            fill(color)
            let points = Self.points(tops, size), path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: size.height))
            path.addLine(to: points[0])
            for (a, b) in zip(points, points.dropFirst()) {
                let middle = (a.x + b.x) / 2
                path.addCurve(
                    to: b, controlPoint1: CGPoint(x: middle, y: a.y), controlPoint2: CGPoint(x: middle, y: b.y))
            }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.close()
            path.fill()
        case let .peaks(tops, color):
            fill(color)
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: size.height))
            Self.points(tops, size).forEach { path.addLine(to: $0) }
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.close()
            path.fill()
        }
    }

    private static func points(_ tops: [Double], _ size: CGSize) -> [CGPoint] {
        tops.enumerated().map { i, top in
            CGPoint(x: size.width * Double(i) / Double(tops.count - 1), y: size.height * top)
        }
    }
}

private extension FixtureLibrary.Scene {
    var layers: [Layer] {
        switch self {
        case .harbor:
            [
                .band(0, 0x24425C), .band(0.2, 0x7C5A68), .band(0.3, 0xC9764F), .sun(0.68, 0.45, 0.09, 0xFFD9A0),
                .hills([0.52, 0.46, 0.5, 0.45, 0.48], 0x3A3F52), .band(0.54, 0x1B3247),
                .hills([0.68, 0.58, 0.7, 0.86, 1], 0x0D1720),
            ]
        case .dunes:
            [
                .band(0, 0xE2A366), .sun(0.7, 0.25, 0.13, 0xFFF0CF), .hills([0.47, 0.34, 0.46, 0.38, 0.4], 0xC67B48),
                .hills([0.64, 0.5, 0.64, 0.58, 0.6], 0x93502F), .hills([0.82, 0.72, 0.8, 0.76, 0.78], 0x4F2A20),
            ]
        case .train:
            [
                .band(0, 0x101A33), .sun(0.22, 0.2, 0.08, 0xE8ECFF),
                .peaks([0.5, 0.3, 0.44, 0.21, 0.43, 0.3, 0.5], 0x23365C), .band(0.55, 0xA6303A),
                .band(0.62, 0xFFE2A1), .band(0.65, 0xA6303A), .band(0.7, 0x5A6B93), .band(0.72, 0x0A1122),
            ]
        case .forest:
            [
                .band(0, 0xA9C8BD), .band(0.36, 0x7FA79A),
                .peaks([0.7, 0.32, 0.68, 0.25, 0.7, 0.36, 0.7, 0.3, 0.7], 0x3F6B62),
                .peaks([0.55, 0.9, 0.52, 0.92, 0.42, 0.92, 0.5, 0.9, 0.58], 0x17342F), .band(0.88, 0x0C1F1C),
            ]
        }
    }
}
#endif
