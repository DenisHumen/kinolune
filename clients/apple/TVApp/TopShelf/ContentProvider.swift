// SPDX-License-Identifier: MPL-2.0
// TV-010 (ADR-NNNN): the Top Shelf of Kinolune on the Apple TV home screen,
// «Continue Watching» and «New» above the app row. Light on purpose: it
// reads the snapshot the app left in the App Group container and nothing
// else (no core, no database, no network). Without a snapshot the system
// shows the app's static Top Shelf image.
import TVServices

final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let store = TopShelfStore.shared(), let snapshot = store.read() else { return nil }
        return Self.content(of: snapshot, in: store)
    }

    static func content(of snapshot: TopShelfSnapshot, in store: TopShelfStore) -> TVTopShelfSectionedContent? {
        let sections = [
            section(String(localized: "Continue Watching"), id: "continue", snapshot.continueWatching, store),
            section(String(localized: "New"), id: "new", snapshot.new, store),
        ].compactMap { $0 }
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }

    private static func section(
        _ title: String, id: String, _ items: [TopShelfSnapshot.Item], _ store: TopShelfStore
    ) -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? {
        let cards = items.compactMap { item -> TVTopShelfSectionedItem? in
            let image = store.images.appendingPathComponent(item.image)
            guard FileManager.default.fileExists(atPath: image.path) else { return nil }
            // An item may be in both sections: the identifier says which.
            let card = TVTopShelfSectionedItem(identifier: id + "." + item.id)
            card.title = item.title
            card.imageShape = .poster
            card.setImageURL(image, for: [.screenScale1x, .screenScale2x])
            if let progress = item.progress { card.playbackProgress = progress }
            let open = TVTopShelfAction(url: TopShelfLink.item(item.id).url)
            card.displayAction = open
            card.playAction = item.playable ? TVTopShelfAction(url: TopShelfLink.play(item.id).url) : open
            return card
        }
        guard !cards.isEmpty else { return nil }
        let collection = TVTopShelfItemCollection(items: cards)
        collection.title = title
        return collection
    }
}
