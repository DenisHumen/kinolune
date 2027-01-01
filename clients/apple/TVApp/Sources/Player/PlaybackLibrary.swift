// SPDX-License-Identifier: MPL-2.0
// TV-009: what the player asks the library: the files of an item on the
// core's stream proxy, the resume point, subtitles, skip segments and the
// next episode (`play_target`), a pre-flight open of the file, progress
// writes, passwords of sources (TV-008) and seek previews. The real library
// is the core (`CoreLibraryBrowser`, pa-ffi media.rs); UI tests use the
// fixture, unit tests a fake.
import CoreGraphics
import Foundation
import ImageIO
import PACore

/// Seek previews of one file.
protocol SeekPreviews: AnyObject, Sendable {
    /// The preview closest to `positionMs`, cropped, or nil. May read a
    /// sheet from the source and decode it: never on the main actor.
    func image(at positionMs: UInt64) -> CGImage?
}

/// The player's view of the library. Calls may block on the network: run
/// them off the main actor.
protocol PlaybackLibrary: Sendable {
    func playTarget(itemID: String) throws -> PlayTarget
    /// Opens the file once, as the player will.
    func checkPlay(_ target: PlayTarget) -> PlayCheck
    func saveProgress(itemID: String, positionMs: UInt64, durationMs: UInt64, watched: Bool) throws
    /// Stores the password in this device's secret store (the Keychain).
    func setSourcePassword(sourceID: Int64, password: String) throws
    func previews(for target: PlayTarget) -> SeekPreviews?
    /// TV-008: the sources of the library and a connection check.
    func sources() throws -> [LibrarySource]
    func checkSource(id: Int64) -> PlayCheck
    /// SUB-053: how the own server of a source is reached now; asks nothing
    /// while a film plays.
    func awayLink(sourceID: Int64) -> AwayLink
    /// The size of a film on the own server; nil: another source, unknown.
    func serverFileSize(_ target: PlayTarget) -> UInt64?
    /// The film as the own server makes it at `kbps`, with the audio and
    /// subtitle streams at these positions in the file; nil: it cannot now.
    /// The address carries the proxy's token: never print it.
    func liveURI(_ target: PlayTarget, kbps: UInt32, audio: UInt32?, subtitle: UInt32?) -> String?
}

/// Not on an own server away from home: demo, fixtures.
extension PlaybackLibrary {
    func awayLink(sourceID _: Int64) -> AwayLink {
        AwayLink(away: false, relayed: false, capKbps: nil, linkKbps: nil)
    }

    func serverFileSize(_: PlayTarget) -> UInt64? { nil }
    func liveURI(_: PlayTarget, kbps _: UInt32, audio _: UInt32?, subtitle _: UInt32?) -> String? { nil }
}

// MARK: - The core

extension CoreLibrary: PlaybackLibrary {
    func playTarget(itemID: String) throws -> PlayTarget {
        try browser.playTarget(itemId: itemID)
    }

    func checkPlay(_ target: PlayTarget) -> PlayCheck {
        browser.checkPlay(sourceId: target.sourceId, relPath: target.relPath)
    }

    func saveProgress(itemID: String, positionMs: UInt64, durationMs: UInt64, watched: Bool) throws {
        _ = try browser.saveProgress(itemId: itemID, positionMs: positionMs, durationMs: durationMs, watched: watched)
    }

    func setSourcePassword(sourceID: Int64, password: String) throws {
        try browser.setSourcePassword(sourceId: sourceID, password: password)
    }

    func previews(for target: PlayTarget) -> SeekPreviews? {
        guard let dir = try? StorageLayout.appContainer().cacheDirectory
            .appendingPathComponent("trickplay", isDirectory: true)
        else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let previews = browser.previews(
            sourceId: target.sourceId, relPath: target.relPath,
            durationMs: target.durationMs, cacheDir: dir.path
        ) else { return nil }
        return CoreSeekPreviews(previews)
    }

    func sources() throws -> [LibrarySource] { try browser.sources() }

    func checkSource(id: Int64) -> PlayCheck { browser.checkSource(sourceId: id) }

    func awayLink(sourceID: Int64) -> AwayLink { browser.awayLink(sourceId: sourceID) }

    func serverFileSize(_ target: PlayTarget) -> UInt64? {
        browser.serverFileSize(sourceId: target.sourceId, relPath: target.relPath)
    }

    func liveURI(_ target: PlayTarget, kbps: UInt32, audio: UInt32?, subtitle: UInt32?) -> String? {
        browser.liveUri(
            sourceId: target.sourceId, relPath: target.relPath, kbps: kbps, audio: audio, subtitle: subtitle
        )
    }
}

/// Previews of the core: JPEG sheets decoded once per sheet, then cropped.
/// Thread-safe: the core object is, and the decoded sheet is under a lock.
final class CoreSeekPreviews: SeekPreviews, @unchecked Sendable {
    private let previews: PlayPreviews
    private var sheet: (id: UInt64, image: CGImage)?
    private let lock = NSLock()

    init(_ previews: PlayPreviews) { self.previews = previews }

    func image(at positionMs: UInt64) -> CGImage? {
        guard let frame = previews.frameAt(positionMs: positionMs) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let image: CGImage
        if let sheet, sheet.id == frame.imageId {
            image = sheet.image
        } else {
            guard let source = CGImageSourceCreateWithData(Data(frame.jpeg) as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            sheet = (frame.imageId, decoded)
            image = decoded
        }
        guard frame.cropWidth > 0, frame.cropHeight > 0 else { return image }
        return image.cropping(to: CGRect(
            x: Int(frame.cropX), y: Int(frame.cropY),
            width: Int(frame.cropWidth), height: Int(frame.cropHeight)
        ))
    }
}

// MARK: - Fixture

/// The made-up library plays a synthetic clip in UI tests: the file named by
/// the environment variable `PA_PLAYER_CLIP` (made by
/// `scripts/make-player-clip.sh`: 2 audio and 2 subtitle tracks) through
/// libmpv, or, without it, the simulated engine (``SimulatedBackend``).
/// `-fixture-source-password` makes the source ask for a password first.
final class FixturePlayback: PlaybackLibrary, @unchecked Sendable {
    static let clipEnvironment = "PA_PLAYER_CLIP"
    static let passwordArgument = "-fixture-source-password"
    /// URI of the simulated clip.
    static let simulatedURI = "fixture://clip"

    private let lock = NSLock()
    private var passwordStored: Bool
    private(set) var saved: [(itemID: String, positionMs: UInt64, watched: Bool)] = []
    private let items: FixtureLibrary

    init(
        askPassword: Bool = ProcessInfo.processInfo.arguments.contains(FixturePlayback.passwordArgument),
        items: FixtureLibrary = FixtureLibrary()
    ) {
        passwordStored = !askPassword
        self.items = items
    }

    static let shared = FixturePlayback()

    /// The clip for an item: the real file when given, else the simulated
    /// one — 20 s for episodes (intro and credits come quickly), 10 min for
    /// movies (time to walk through the OSD).
    func clipURI(episode: Bool) -> String {
        if let path = ProcessInfo.processInfo.environment[Self.clipEnvironment], !path.isEmpty {
            return URL(fileURLWithPath: path).absoluteString
        }
        return episode ? Self.simulatedURI : Self.simulatedURI + "?ms=600000"
    }

    private var hasClip: Bool {
        !(ProcessInfo.processInfo.environment[Self.clipEnvironment] ?? "").isEmpty
    }

    func playTarget(itemID: String) throws -> PlayTarget {
        guard let item = try items.item(id: itemID), item.kind != .show else {
            throw LibraryBrowseError.Invalid(details: "no item \(itemID)")
        }
        var next: PlayNext?
        var segments: [PlaySkipSegment] = []
        if item.kind == .episode, let showID = item.showID {
            let episodes = FixtureLibrary.episodeList(showID: showID).filter { ($0.season ?? 1) == (item.season ?? 1) }
            if let at = episodes.firstIndex(where: { $0.id == item.id }), at + 1 < episodes.count {
                let n = episodes[at + 1]
                next = PlayNext(itemId: n.id, title: n.title, season: n.season.map(Int64.init),
                                episode: n.episode.map(Int64.init), imageUrl: nil)
            }
            // An intro early on and credits at the end of the 20 s clip.
            segments = [
                PlaySkipSegment(kind: .intro, startMs: 2000, endMs: 8000),
                PlaySkipSegment(kind: .credits, startMs: 16000, endMs: 20000),
            ]
        }
        // The demo films (DOC-014) have their own length: the clip is that long.
        let demoMs = DemoFilms.current == nil ? nil : item.durationMs
        if demoMs != nil { segments = [] }
        let lengthMs = demoMs ?? (item.kind == .episode || hasClip ? 20000 : 600_000)
        let startMs = Double(lengthMs) * (item.progress ?? 0)
        return PlayTarget(
            itemId: item.id,
            kind: item.kind == .episode ? .episode : .movie,
            title: item.title,
            showTitle: item.showTitle,
            posterUrl: nil,
            season: item.season.map(Int64.init),
            episode: item.episode.map(Int64.init),
            uris: [clipURI(episode: item.kind == .episode)],
            // An MP4 clip stands for a film in HDR, which AVPlayer gets.
            media: clipURI(episode: item.kind == .episode).hasSuffix(".mp4")
                ? AppleMediaFacts(container: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "hevc", hdr: ["hdr10"])
                : AppleMediaFacts(),
            startPositionMs: UInt64(startMs),
            durationMs: UInt64(lengthMs),
            sourceId: 1,
            relPath: "Fixture/\(item.id).mkv",
            sourceName: "Fixture NAS",
            passwordMissing: !lock.withLock { passwordStored },
            subtitles: [],
            skipSegments: segments,
            next: next
        )
    }

    func checkPlay(_ target: PlayTarget) -> PlayCheck {
        lock.withLock { passwordStored }
            ? .ready
            : .passwordNeeded(sourceId: target.sourceId, sourceName: target.sourceName, username: "viewer")
    }

    func saveProgress(itemID: String, positionMs: UInt64, durationMs _: UInt64, watched: Bool) throws {
        lock.withLock { saved.append((itemID, positionMs, watched)) }
    }

    func setSourcePassword(sourceID _: Int64, password: String) throws {
        guard !password.isEmpty else { throw LibraryBrowseError.Invalid(details: "empty password") }
        lock.withLock { passwordStored = true }
    }

    func previews(for _: PlayTarget) -> SeekPreviews? { nil }

    func sources() throws -> [LibrarySource] {
        [LibrarySource(
            id: 1, kind: "smb", name: "Fixture NAS", address: "smb://nas.invalid/media",
            username: "viewer", passwordMissing: !lock.withLock { passwordStored }, enabled: true,
            online: lock.withLock { passwordStored } ? true : nil, lastError: nil
        )]
    }

    func checkSource(id: Int64) -> PlayCheck {
        lock.withLock { passwordStored }
            ? .ready
            : .passwordNeeded(sourceId: id, sourceName: "Fixture NAS", username: "viewer")
    }
}
