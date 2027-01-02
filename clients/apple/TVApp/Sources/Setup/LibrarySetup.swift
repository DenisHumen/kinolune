// SPDX-License-Identifier: MPL-2.0
// TV-008: filling an Apple TV that has nothing: the code for a phone with
// Kinolune (its sources with their passwords and its profiles come over,
// ADR-0151), an SMB or WebDAV source typed here, reading the files. All of it
// is the core (pa-ffi family.rs, fill.rs); UI tests use ``FixtureSetup``.
import Foundation
import PACore
import UIKit

/// Calls block on the network: run them off the main actor.
protocol LibrarySetup: Sendable {
    var isPaired: Bool { get }
    var devices: [FamilyDevice] { get }
    /// The sync of the family while the app is open.
    func start()
    func stop()
    func listen(_ listener: FamilyListener)
    /// UI-050: what plays here, for the phones; nil: the player closed.
    func tellPlaying(_ playing: FamilyPlaying?)
    /// EXT-005: how the title that a device asked for went.
    func answer(_ ask: FamilyAsk, _ answer: FamilyOpenAnswer)
    /// SYNC-023: where the player here is, for the other devices.
    func beat(_ beat: LivePlayback.Beat)
    /// The app is in front or not: the pace of the sync through a folder.
    func setForeground(_ foreground: Bool)
    /// SYNC-023: sync through the cloud (Kinolune+).
    func cloudSync() throws -> FamilyCloud
    func setCloudSync(_ on: Bool) throws -> FamilyCloud
    func cloudSyncNow(base: URL, account: String, token: String) throws -> FamilyCloud
    /// SUB-051: brings this device to the others of the account, or makes
    /// room for them.
    func accountStep(base: URL, account: String, token: String, agreed: Bool, moves: Bool) throws -> FamilyAccount
    /// The person signed in here: a removed device may come back.
    func accountForgive()
    /// SUB-039: this device in its family.
    var deviceID: String { get }
    /// SUB-039: whether Kinolune+ covers the remote away from home, and
    /// until when (nil: until the next call).
    func allowAway(_ allowed: Bool, until: Date?)
    /// The devices that listen on the event stream of the account now.
    func awayHere(_ devices: [String])
    /// A frame of that stream; checked in the core like one from home.
    func awayFrame(_ json: String)
    /// What the core wants posted for devices away from home.
    func listenAway(_ post: @escaping @Sendable (String) -> Void)
    /// SUB-053: whether Kinolune+ covers our relay to the own servers, and
    /// until when (nil: until the next call).
    func allowRelay(_ allowed: Bool, until: Date?)
    /// Grants this Apple TV and the own servers our relay for some days;
    /// throws ``RelayGrantError``.
    func relayGrant(base: URL, account: String, token: String) throws -> RelayGrant
    /// The own servers that use our relay, by their nodes; asks nothing over
    /// the network.
    func relayServers() -> [String]
    /// The Apple TV is in another network: the ways to the own servers are
    /// looked for again.
    func networkChanged()
    func offer() throws -> FamilySetupOffer
    /// nil: no phone yet.
    func wait() throws -> FamilySetupReceived?
    func cancelOffer()
    func leave() throws
    func shares(host: String, username: String, password: String) throws -> [String]
    func add(_ form: NewSourceForm) throws -> AddedSource
    /// Every source (nil) or one; returns when it is done.
    func fill(source: Int64?, listener: FillListener) throws -> FillReport
    /// Only the titles, posters and descriptions of what was read (BUG-806).
    func describe(listener: FillListener) throws -> FillReport
    /// The last run of details left something out, also one that the core
    /// began by itself (BUG-909).
    var detailsOwed: Bool { get }
    func stopFilling()
    /// Sources never read to the end here, as one of another device.
    func sourcesToFill() -> [Int64]
    /// BUG-905: the own servers tell at once that films came or went. Again
    /// after the sources changed.
    func listenToServers(_ listener: ServerNewsListener)
    func leaveServers()
    /// What was deleted at an own server leaves the library; true: something
    /// did. Waits for nothing but the server.
    func forgetGone(source: Int64) throws -> Bool
    /// Lists the files of one source anew; titles and posters come later.
    /// Waits for a scan that runs.
    func refresh(source: Int64) throws -> SourceChange
}

extension LibrarySetup {
    var detailsOwed: Bool { false }
}

final class CoreSetup: LibrarySetup, @unchecked Sendable {
    private let browser: CoreLibraryBrowser
    private let family: FamilySync
    private let cache: URL

    init(library: CoreLibrary, layout: StorageLayout, name: String) throws {
        browser = library.browser
        cache = layout.cacheDirectory.appendingPathComponent("metadata", isDirectory: true)
        // SYNC-027: what the other devices know comes instead of a scan.
        do { try library.browser.shareReady(cacheDir: cache.path) } catch {
            print("Ready library not shared: \(error)")
        }
        // BUG-902: with the anime database of the phone the same questions
        // are asked here, and its answers fit.
        library.browser.prepareAnimeData(cacheDir: cache.path, bundled: AnimeDatabase.bundled?.path)
        let data = layout.dataDirectory.appendingPathComponent("family", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        family = try FamilySync.open(
            library: library.browser, dataDir: data.path, deviceName: name,
            browser: NWBrowserPlatformBrowser(), announcer: NetServiceAnnouncer()
        )
    }

    var isPaired: Bool { family.isPaired() }
    var devices: [FamilyDevice] { family.devices() }
    func start() {
        do { _ = try family.start() } catch { print("Family sync not started: \(error)") }
    }

    func stop() { family.stop() }
    func listen(_ listener: FamilyListener) { family.listen(listener: listener) }
    func tellPlaying(_ playing: FamilyPlaying?) {
        do { try family.tellPlaying(playing: playing) } catch { print("Remote: not told: \(error)") }
    }

    func answer(_ ask: FamilyAsk, _ answer: FamilyOpenAnswer) {
        do { try family.answer(ask: ask, answer: answer) } catch { print("Remote: not answered: \(error)") }
    }

    func beat(_ beat: LivePlayback.Beat) {
        do {
            _ = try family.heartbeat(
                itemId: beat.itemID, positionMs: beat.positionMs,
                durationMs: beat.durationMs > 0 ? beat.durationMs : nil, playing: beat.playing
            )
        } catch { print("Live progress: not told: \(error)") }
    }

    func setForeground(_ foreground: Bool) { family.setForeground(foreground: foreground) }

    func cloudSync() throws -> FamilyCloud { try family.cloudSync() }
    func setCloudSync(_ on: Bool) throws -> FamilyCloud { try family.setCloudSync(on: on) }
    func cloudSyncNow(base: URL, account: String, token: String) throws -> FamilyCloud {
        try family.cloudSyncNow(baseUrl: base.absoluteString, accountId: account, serviceToken: token)
    }

    func accountStep(base: URL, account: String, token: String, agreed: Bool, moves: Bool) throws -> FamilyAccount {
        try family.accountStep(
            baseUrl: base.absoluteString, accountId: account, serviceToken: token, agreed: agreed, moves: moves
        )
    }

    func accountForgive() { family.accountForgive() }

    private final class Away: FamilyAwayListener, @unchecked Sendable {
        let post: @Sendable (String) -> Void
        init(_ post: @escaping @Sendable (String) -> Void) { self.post = post }
        func onRemoteAway(body: String) { post(body) }
    }

    var deviceID: String { family.deviceId() }
    func allowAway(_ allowed: Bool, until: Date?) {
        family.setAwayAllowed(allowed: allowed, untilMs: until.map { Int64($0.timeIntervalSince1970 * 1000) })
    }

    func awayHere(_ devices: [String]) { family.awayHere(devices: devices) }
    func awayFrame(_ json: String) { _ = family.awayFrame(json: json) }
    func listenAway(_ post: @escaping @Sendable (String) -> Void) { family.listenAway(listener: Away(post)) }

    func allowRelay(_ allowed: Bool, until: Date?) {
        browser.setRelayAllowed(allowed: allowed, untilMs: until.map { Int64($0.timeIntervalSince1970 * 1000) })
    }

    func relayGrant(base: URL, account: String, token: String) throws -> RelayGrant {
        try browser.relayGrant(baseUrl: base.absoluteString, accountId: account, serviceToken: token)
    }

    func relayServers() -> [String] { browser.relayServers() }
    func networkChanged() { browser.networkChanged() }

    func offer() throws -> FamilySetupOffer { try family.setupOffer() }
    func wait() throws -> FamilySetupReceived? { try family.setupWait(timeoutMs: 3000) }
    func cancelOffer() { family.setupCancel() }
    func leave() throws { try family.leave() }
    func shares(host: String, username: String, password: String) throws -> [String] {
        try browser.smbShares(host: host, username: username, password: password)
    }

    func add(_ form: NewSourceForm) throws -> AddedSource { try browser.addSource(form: form) }
    func fill(source: Int64?, listener: FillListener) throws -> FillReport {
        try browser.fillLibrary(
            sourceId: source, cacheDir: cache.path, language: Self.language, listener: listener
        )
    }

    var detailsOwed: Bool { browser.detailsOwed() }
    func describe(listener: FillListener) throws -> FillReport {
        try browser.describeLibrary(cacheDir: cache.path, language: Self.language, listener: listener)
    }

    func stopFilling() { browser.stopFilling() }
    func listenToServers(_ listener: ServerNewsListener) {
        do { try browser.listenToServers(listener: listener) } catch { print("Servers not listened to: \(error)") }
    }

    func leaveServers() { browser.leaveServers() }
    func forgetGone(source: Int64) throws -> Bool { try browser.forgetGone(sourceId: source) }
    func refresh(source: Int64) throws -> SourceChange { try browser.refreshSource(sourceId: source) }
    func sourcesToFill() -> [Int64] { (try? browser.sourcesToFill()) ?? [] }

    static var language: String { metadataLanguage(Locale.preferredLanguages.first ?? "en-US") }

    /// `ru-RU`, as the providers of posters and descriptions take it. The
    /// same as on the phone, whatever the region (`metadataLanguageFor` in
    /// l10n.dart): the answers it has are in these languages (BUG-902).
    static func metadataLanguage(_ preferred: String) -> String {
        switch Locale(identifier: preferred).language.languageCode?.identifier {
        case "ru": "ru-RU"
        case "uk": "uk-UA"
        default: "en-US"
        }
    }
}

/// META-030: the anime database put into the app by the release build; a
/// build without it downloads it.
enum AnimeDatabase {
    static let folder = "anime-db"
    static var bundled: URL? {
        Bundle.main.url(forResource: "anime-offline-ids.jsonl", withExtension: "zst", subdirectory: folder)
    }

    static func licence(in bundle: Bundle) -> URL? {
        bundle.url(forResource: "LICENSE", withExtension: "anime-offline-database", subdirectory: folder)
    }
}

/// Made-up setup (`-fixture-library`): the «phone» takes the code after a
/// few seconds with `-fixture-phone`, a scan counts to the end.
final class FixtureSetup: LibrarySetup, @unchecked Sendable {
    static let phoneArgument = "-fixture-phone"
    static let shared = FixtureSetup()

    private let lock = NSLock()
    private var paired = false
    private var waits = 0
    private var stopped = false
    /// Sources another device added (tests).
    private var arrived: [Int64] = []
    private let hasPhone: Bool

    init(
        hasPhone: Bool = ProcessInfo.processInfo.arguments.contains(FixtureSetup.phoneArgument), paired: Bool = false
    ) {
        self.hasPhone = hasPhone
        self.paired = paired
    }

    var isPaired: Bool { lock.withLock { paired } }
    var devices: [FamilyDevice] {
        guard isPaired else { return [] }
        return [
            FamilyDevice(id: "tv", name: "Apple TV", thisDevice: true, online: true, away: false),
            FamilyDevice(id: "phone", name: "Sample Phone", thisDevice: false, online: true, away: false),
        ]
    }

    func start() {}
    func stop() {}
    private var listener: FamilyListener?
    func listen(_ listener: FamilyListener) { lock.withLock { self.listener = listener } }
    /// The family changed (tests).
    func change(_ change: FamilyChange) { lock.withLock { listener }?.onChange(change: change) }
    /// What the family was sent, in order (tests).
    private var sent: [String] = []
    var told: [String] { lock.withLock { sent } }
    func tellPlaying(_ playing: FamilyPlaying?) {
        lock.withLock { sent.append(playing == nil ? "ended" : "state") }
    }

    func answer(_ ask: FamilyAsk, _ answer: FamilyOpenAnswer) {
        let word = switch answer {
        case .opening: "opening"
        case .playing: "playing"
        case let .no(why): "no/" + why
        }
        lock.withLock { sent.append(ask.id + ":" + word) }
    }

    func beat(_: LivePlayback.Beat) {}
    func setForeground(_: Bool) {}

    /// Rounds the cloud was asked for (tests).
    private(set) var rounds = 0
    private var cloud = CloudSync.off
    /// What the next rounds answer (tests).
    var cloudError: String?
    func cloudSync() -> FamilyCloud { lock.withLock { cloud } }
    func setCloudSync(_ on: Bool) -> FamilyCloud {
        lock.withLock {
            cloud.enabled = on
            return cloud
        }
    }

    /// What the account step answers, and how often a removal was forgiven (tests).
    var accountAnswer: FamilyAccount = .unsupported
    private(set) var forgiven = 0
    func accountStep(base _: URL, account _: String, token _: String, agreed _: Bool, moves _: Bool) -> FamilyAccount {
        accountAnswer
    }

    func accountForgive() { lock.withLock { forgiven += 1 } }
    func cloudSyncNow(base _: URL, account _: String, token _: String) -> FamilyCloud {
        lock.withLock {
            rounds += 1
            cloud.lastError = cloudError
            if cloudError == nil { cloud.lastSyncMs = 1 }
            cloud.devices = 1
            return cloud
        }
    }

    let deviceID = "tv"
    /// SUB-039: what the remote away from home was told, in order (tests).
    private var awayLog: [String] = []
    private var postAway: (@Sendable (String) -> Void)?
    var away: [String] { lock.withLock { awayLog } }
    func allowAway(_ allowed: Bool, until _: Date?) { lock.withLock { awayLog.append("allowed \(allowed)") } }
    func awayHere(_ devices: [String]) {
        lock.withLock { awayLog.append("here " + devices.joined(separator: ",")) }
    }

    func awayFrame(_ json: String) { lock.withLock { awayLog.append("frame " + json) } }
    func listenAway(_ post: @escaping @Sendable (String) -> Void) { lock.withLock { postAway = post } }
    /// The core has a frame for a device away from home (tests).
    func sendAway(_ body: String) { lock.withLock { postAway }?(body) }

    /// SUB-053: what was asked about our relay, in order (tests).
    private var relayCalls: [String] = []
    var relayLog: [String] { lock.withLock { relayCalls } }
    private var relaySays: Result<RelayGrant, Error> = .success(RelayGrant(
        servers: 1, url: "https://relay.invalid", expiresMs: nil, told: 1, waiting: 0, refused: nil
    ))
    /// What the next grants answer (tests).
    var relayAnswer: Result<RelayGrant, Error> {
        get { lock.withLock { relaySays } }
        set { lock.withLock { relaySays = newValue } }
    }

    private var relayNodes = ["n1"]
    /// The own servers at our relay (tests).
    var relayHomes: [String] {
        get { lock.withLock { relayNodes } }
        set { lock.withLock { relayNodes = newValue } }
    }

    func relayServers() -> [String] { relayHomes }
    func allowRelay(_ allowed: Bool, until _: Date?) { lock.withLock { relayCalls.append("allowed \(allowed)") } }
    func relayGrant(base _: URL, account _: String, token _: String) throws -> RelayGrant {
        try lock.withLock { () -> Result<RelayGrant, Error> in
            relayCalls.append("grant")
            return relaySays
        }.get()
    }

    func networkChanged() { lock.withLock { relayCalls.append("network") } }

    func offer() throws -> FamilySetupOffer {
        FamilySetupOffer(code: "123456", qr: "kinolune://setup?v=1&c=123456&n=Apple%20TV")
    }

    func wait() throws -> FamilySetupReceived? {
        Thread.sleep(forTimeInterval: 1)
        return lock.withLock {
            waits += 1
            guard hasPhone, waits > 3 else { return nil }
            paired = true
            return FamilySetupReceived(deviceName: "Sample Phone", complete: true, sources: 2)
        }
    }

    func cancelOffer() {}
    func leave() throws { lock.withLock { paired = false } }
    func shares(host _: String, username _: String, password _: String) throws -> [String] { ["Movies", "Music", "Backup"] }

    /// Only the password «right» opens the made-up server.
    func add(_ form: NewSourceForm) throws -> AddedSource {
        guard form.username.isEmpty || form.password == "right" else {
            return AddedSource(sourceId: nil, check: .passwordNeeded(sourceId: 0, sourceName: form.address, username: form.username))
        }
        return AddedSource(sourceId: 7, check: .ready)
    }

    /// Files put off are read after the details, as by the core (tests).
    var readsTheRest = false

    func fill(source _: Int64?, listener: FillListener) throws -> FillReport {
        lock.withLock { stopped = false }
        var stages = [(FillStage.listing, UInt64(0)), (.reading, 40), (.details, 20)]
        if readsTheRest { stages.append((.reading, 40)) }
        for (stage, total) in stages {
            for step in 1 ... 12 {
                if lock.withLock({ stopped }) { return FillReport(files: 40, errors: [], detailsFailed: false, cancelled: true) }
                Thread.sleep(forTimeInterval: 0.15)
                let files = stage == .listing ? UInt64(step * 3) : 40
                listener.onProgress(progress: FillProgress(stage: stage, files: files, done: total * UInt64(step) / 12, total: total))
            }
        }
        return FillReport(files: 40, errors: [], detailsFailed: false, cancelled: false)
    }

    func describe(listener: FillListener) throws -> FillReport { try fill(source: nil, listener: listener) }

    func stopFilling() { lock.withLock { stopped = true } }

    private var servers: ServerNewsListener?
    private var looked: [Int64] = []
    /// What the next looks at a source find (tests).
    var change: SourceChange {
        get { lock.withLock { found } }
        set { lock.withLock { found = newValue } }
    }

    private var found = SourceChange(found: false, gone: false)
    /// The sources that were looked at, in order (tests).
    var refreshed: [Int64] { lock.withLock { looked } }
    var listens: Bool { lock.withLock { servers != nil } }
    func listenToServers(_ listener: ServerNewsListener) { lock.withLock { servers = listener } }
    func leaveServers() { lock.withLock { servers = nil } }
    /// The server has something new (tests).
    func news(source: Int64, opened: Bool = false) {
        lock.withLock { servers }?.onNews(sourceId: source, opened: opened)
    }

    private var went = false
    /// A film was deleted at the server (tests).
    func deleteAtServer() { lock.withLock { went = true } }
    func forgetGone(source _: Int64) throws -> Bool {
        lock.withLock {
            defer { went = false }
            return went
        }
    }

    func refresh(source: Int64) throws -> SourceChange {
        lock.withLock {
            looked.append(source)
            return found
        }
    }

    func sourcesToFill() -> [Int64] { lock.withLock { arrived } }
    func arrive(_ id: Int64) { lock.withLock { arrived.append(id) } }
}
