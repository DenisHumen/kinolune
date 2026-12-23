// SPDX-License-Identifier: MPL-2.0
// EXT-005: one title, its seasons and the device it will play on; shared by
// its page, its episodes and its list of devices.
import SwiftUI
import WatchRemoteKit

@MainActor
final class TitleModel: ObservableObject {
    /// From a list or the last answer: shown before the iPhone answers.
    let card: WatchCard
    let library: WatchLibrary
    @Published private(set) var page: WatchTitle?
    @Published private(set) var trouble: WatchTrouble?
    @Published private(set) var gone = false

    @Published private(set) var devices: WatchDevices?
    @Published private(set) var devicesTrouble: WatchTrouble?
    /// Chosen here; holds for this page.
    @Published private(set) var picked: String?
    /// The button was pressed before the devices were known.
    @Published private(set) var waiting = false

    @Published var season: Int?

    private var pageTask: Task<Void, Never>?
    private var devicesTask: Task<Void, Never>?

    init(card: WatchCard, library: WatchLibrary) {
        self.card = card
        self.library = library
    }

    /// Both at once: the page does not wait for the network of the devices.
    func open() {
        Task { await load() }
        Task { await loadDevices() }
    }

    func load() async {
        // Its own task: a page that slides away does not cut the answer.
        if let pageTask { return await pageTask.value }
        let task = Task {
            switch await library.title(card.id) {
            case let .page(new):
                page = new
                trouble = nil
                if season == nil { season = new.play?.season ?? new.seasons.first?.number }
            case .gone: gone = true
            case let .trouble(new): trouble = new
            }
            pageTask = nil
        }
        pageTask = task
        await task.value
    }

    func loadDevices() async {
        if let devicesTask { return await devicesTask.value }
        let task = Task {
            switch await library.devices() {
            case let .page(new):
                devices = new
                devicesTrouble = nil
            case .gone: devices = WatchDevices(devices: [], chosen: nil)
            case let .trouble(new): devicesTrouble = new
            }
            devicesTask = nil
        }
        devicesTask = task
        await task.value
    }

    /// The picture that was tapped stays; another one only instead of an old
    /// or a missing one.
    var pictured: WatchCard {
        guard let key = card.wide, !library.staleArt.contains(key) else {
            // The page of an episode is that of its show; its own card is `play`.
            let play = page?.play
            return play?.id == card.id ? play ?? card : page?.card ?? card
        }
        return card
    }

    /// The one picked here, else what the iPhone suggests.
    var device: WatchDevice? {
        let all = devices?.devices ?? []
        return all.first { $0.id == picked } ?? all.first { $0.id == devices?.chosen } ?? all.first
    }

    var otherDevices: Bool { (devices?.devices.count ?? 0) > 1 }

    func pick(_ device: WatchDevice) { picked = device.id }

    /// Nil: there is nowhere to play.
    func readyDevice() async -> WatchDevice? {
        if device == nil {
            waiting = true
            await loadDevices()
            waiting = false
        }
        return device
    }
}

extension TitleModel: Hashable {
    nonisolated static func == (a: TitleModel, b: TitleModel) -> Bool { a === b }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// A list that comes in pages.
@MainActor
final class Pages: ObservableObject {
    enum Tail: Equatable {
        case loading, more, end, gone
        case trouble(WatchTrouble)
    }

    typealias Load = @MainActor (_ offset: Int) async -> WatchAnswer<WatchItems>

    @Published private(set) var items: [WatchCard] = []
    @Published private(set) var tail: Tail = .loading

    private var load: Load?
    /// The iPhone answers this one with a single page.
    private var single = false
    private var offset = 0
    private var busy = false
    /// An answer to what was asked before `start` is not for this list.
    private var turn = 0

    var isEmpty: Bool { items.isEmpty && tail == .end }

    /// Something stands under the last row.
    var hasTail: Bool {
        switch tail {
        case .loading, .trouble: true
        case .more, .end, .gone: false
        }
    }

    /// `keep`: the old rows stay until the new ones are here.
    func start(single: Bool = false, keep: Bool = false, _ load: @escaping Load) {
        self.load = load
        self.single = single
        turn += 1
        offset = 0
        busy = false
        tail = .loading
        if !keep { items = [] }
        next()
    }

    /// One of these pictures belongs to a card here.
    func show(_ keys: Set<String>) -> Bool {
        items.contains { card in
            [card.art, card.wide].contains { $0.map(keys.contains) == true }
        }
    }

    func next() { Task { await more() } }

    /// The row `card` is on the screen: the last one brings the next page.
    func shown(_ card: WatchCard) {
        if card.id == items.last?.id, tail == .more { next() }
    }

    func more() async {
        guard let load, !busy, tail != .end, tail != .gone else { return }
        busy = true
        tail = .loading
        let mine = turn
        let answer = await load(offset)
        guard mine == turn else { return }
        busy = false
        switch answer {
        case let .page(page):
            var seen = Set(offset == 0 ? [] : items.map(\.id))
            let new = page.items.filter { seen.insert($0.id).inserted }
            items = offset == 0 ? new : items + new
            offset += page.items.count
            tail = single || page.items.isEmpty || offset >= page.total ? .end : .more
        case .gone:
            tail = .gone
        case let .trouble(trouble):
            tail = .trouble(trouble)
        }
    }
}
