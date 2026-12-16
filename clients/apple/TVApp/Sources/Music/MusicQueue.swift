// SPDX-License-Identifier: MPL-2.0
// TV-013: the music queue — tracks, the play order (shuffled or not), the
// current position, repeat and what the user queued. Pure logic with the
// rules of `MusicQueue` of the Flutter app (pa_player, MUS-003): tracks
// queued with Play Next or Add to Queue form a block right after the
// current one; shuffle keeps the current track and that block.
import Foundation

struct MusicQueue: Equatable {
    enum RepeatMode: String, CaseIterable {
        case off, all, one

        /// off → all → one → off.
        var next: RepeatMode {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }
    }

    /// One track of the queue; the same track may be queued twice.
    struct Entry: Equatable, Identifiable {
        let id: Int
        let trackID: String
        var queued = false
    }

    /// In play order.
    private(set) var entries: [Entry] = []
    private(set) var position = 0
    private(set) var shuffled = false
    var repeatMode: RepeatMode = .off
    /// Name of the album, artist or playlist it was started from.
    private(set) var source: String?
    /// The order to return to when shuffle is turned off.
    private var original: [Entry]?
    private var nextID = 0

    var isEmpty: Bool { entries.isEmpty }
    var current: Entry? { entries.indices.contains(position) ? entries[position] : nil }
    var upNext: [Entry] { Array(entries.dropFirst(position + 1)) }
    private var queuedCount: Int { upNext.prefix { $0.queued }.count }

    private mutating func make(_ trackIDs: [String], queued: Bool = false) -> [Entry] {
        trackIDs.map { id in
            defer { nextID += 1 }
            return Entry(id: nextID, trackID: id, queued: queued)
        }
    }

    /// A new queue starting at `index`; with `shuffle` that track is first
    /// and the others follow in a random order.
    mutating func replace(
        _ trackIDs: [String], index: Int = 0, shuffle: Bool = false, source: String? = nil
    ) {
        self.source = source
        let list = make(trackIDs)
        shuffled = shuffle
        guard list.indices.contains(index) else {
            (entries, original, position) = (list, shuffle ? list : nil, 0)
            return
        }
        if shuffle {
            original = list
            entries = [list[index]] + list.filter { $0.id != list[index].id }.shuffled()
            position = 0
        } else {
            original = nil
            entries = list
            position = index
        }
    }

    mutating func clear() { replace([]) }

    mutating func moveTo(_ position: Int) {
        if entries.indices.contains(position) { self.position = position }
    }

    /// The next track for a press on «Next»; nil at the end without repeat.
    /// Repeat One does not trap the user.
    var nextPosition: Int? {
        if position + 1 < entries.count { return position + 1 }
        return repeatMode == .off || entries.isEmpty ? nil : 0
    }

    var previousPosition: Int? {
        if position > 0 { return position - 1 }
        return repeatMode == .off || entries.isEmpty ? nil : entries.count - 1
    }

    mutating func setShuffled(_ on: Bool) {
        guard on != shuffled else { return }
        shuffled = on
        guard let current else { return }
        let queued = Array(upNext.prefix(queuedCount))
        let kept = Set(queued.map(\.id) + [current.id])
        if on {
            original = entries
            entries = [current] + queued + entries.filter { !kept.contains($0.id) }.shuffled()
            position = 0
        } else {
            let rest = (original ?? entries).filter { !kept.contains($0.id) || $0.id == current.id }
            let at = rest.firstIndex { $0.id == current.id } ?? 0
            entries = Array(rest[...at]) + queued + Array(rest[(at + 1)...])
            position = at
            original = nil
        }
    }

    /// Right after the current track (`next`), or after what was queued
    /// before.
    mutating func add(_ trackIDs: [String], next: Bool) {
        guard !trackIDs.isEmpty else { return }
        guard let current else { return replace(trackIDs) }
        let added = make(trackIDs, queued: true)
        entries.insert(contentsOf: added, at: position + 1 + (next ? 0 : queuedCount))
        if let at = original?.firstIndex(where: { $0.id == current.id }) {
            original?.insert(contentsOf: added, at: at + 1)
        }
    }

    /// Removes a track after the current one.
    mutating func removeUpNext(id: Int) {
        guard let at = entries.firstIndex(where: { $0.id == id }), at > position else { return }
        entries.remove(at: at)
        original?.removeAll { $0.id == id }
    }
}
