// SPDX-License-Identifier: MPL-2.0
// TV-008: the state of setting up this Apple TV: the code on the screen
// until a phone takes it, the scan that follows, the family's sync while
// the app is open. One for the app: a scan goes on while one looks around.
import Foundation
import OSLog
import PACore
import UIKit

@MainActor
final class SetupModel: ObservableObject {
    enum Phone: Equatable {
        case idle
        case waiting(FamilySetupOffer)
        case received(FamilySetupReceived)
        case failed(String)
    }

    @Published private(set) var phone: Phone = .idle
    @Published private(set) var devices: [FamilyDevice] = []
    /// The scan that runs.
    @Published private(set) var progress: FillProgress?
    /// How the last scan ended.
    @Published private(set) var report: FillReport?

    private(set) var service: LibrarySetup?
    private var phoneTask: Task<Void, Never>?
    /// Takes the last code away; the next one waits for it, else it would
    /// take the new one.
    private var closing: Task<Void, Never>?
    private(set) var filling = false
    /// Stop was pressed, maybe before the core had begun.
    private var stopping = false
    private var again: Set<Int64?> = []
    /// Asked to be read since the app came to the front: a server that is
    /// off is not asked at every change of the family.
    private var asked: Set<Int64> = []
    /// The last scan was stopped by hand since then: only the next return to
    /// the app or a scan asked for goes on with it.
    private var stoppedByHand = false
    /// What ``fill(source:)`` reads now; nil: every source.
    private var current: Int64?
    /// Answered while a scan went that may have passed them by.
    private var answered: Set<Int64> = []
    /// LIB-030: a repair at launch came before the service was open.
    private var fillWhenOpen = false
    /// BUG-734: the library is being read again after a change of the family;
    /// what comes meanwhile asks for one more round, not for one each.
    private var reloading = false
    private var reloadAgain = false
    /// Between two rounds.
    private let reloadPause: Duration
    /// BUG-902: between two looks at the titles and posters that come.
    private let detailsPause: Duration
    /// The screens are read while titles come: nothing moves in them.
    private var looking = false
    private var lookAgain = false
    private var nextLook = ContinuousClock.now
    /// The app is in front.
    private var front = false
    /// BUG-799: the scan that runs is a check of every source that nobody
    /// asked for: its steps and errors are not shown.
    private var quiet = false
    /// The last step of the scan that runs, shown or not.
    private var latest: FillProgress?
    /// When every source was last looked through.
    private var checkedAt: Date?
    private let checkEvery: TimeInterval
    private let now: () -> Date
    /// Sources may wait to be read: a video or a check was in the way.
    private var putOff = false
    /// BUG-799: the next try of a source that did not answer.
    private var retry: Task<Void, Never>?
    private var tries = 0
    /// BUG-806: the last scan that was not stopped ended with errors. With
    /// no source left to read, posters and descriptions are missing.
    private var owed = false
    /// The scan that runs is another try for them.
    private var retrying = false
    /// Sources tried since the app came to the front.
    private var tried: Set<Int64> = []
    private let retryPauses: [Duration]
    /// BUG-905: sources whose server has something new.
    private var news: Set<Int64> = []
    private var lookingAtNews = false
    private var lining: Task<Void, Never>?
    private var relisting: Set<Int64> = []
    private var relistAgain: Set<Int64> = []
    private var undescribed: Set<Int64> = []
    private let newsPause: Duration
    /// A video or another page is over the tabs: nothing is read by itself.
    var isCovered: @MainActor () -> Bool = { false }
    /// Files or profiles came: the screens read the library again.
    var onLibraryChanged: (() async -> Void)?
    /// Films came or went on another device: open pages read theirs again.
    var onNews: (@MainActor () -> Void)?
    /// SYNC-023: own changes wait for the cloud.
    var onCloudPending: (() -> Void)?
    /// The devices of the family, or its key, changed.
    var onFamilyChanged: (() -> Void)?
    /// TV-014: the name of another device and the title it started.
    var onPlayingElsewhere: ((String, String) -> Void)?

    var isPaired: Bool { devices.contains { !$0.thisDevice } }

    /// The first pause is longer than the minute for which the core does not
    /// ask an own server again that refused this device.
    nonisolated static let retryPauses: [Duration] = [65, 120, 180, 300, 300, 600].map { .seconds($0) }

    init(
        reloadPause: Duration = .seconds(1), detailsPause: Duration = .seconds(2), retryPauses: [Duration] = SetupModel.retryPauses,
        newsPause: Duration = .milliseconds(300), checkEvery: TimeInterval = 15 * 60, now: @escaping () -> Date = Date.init
    ) {
        self.reloadPause = reloadPause
        self.detailsPause = detailsPause
        self.retryPauses = retryPauses
        self.newsPause = newsPause
        self.checkEvery = checkEvery
        self.now = now
    }

    private final class Changes: FamilyListener, @unchecked Sendable {
        let tell: @Sendable (FamilyChange) -> Void
        let elsewhere: @Sendable (String, String) -> Void
        init(_ tell: @escaping @Sendable (FamilyChange) -> Void, elsewhere: @escaping @Sendable (String, String) -> Void) {
            self.tell = tell
            self.elsewhere = elsewhere
        }

        func onChange(change: FamilyChange) { tell(change) }
        func onPlayingElsewhere(device: String, itemId: String) { elsewhere(device, itemId) }
        func onRemote(command: FamilyRemoteCommand) {
            Task { @MainActor in RemoteLink.shared.run(command) }
        }
        func onPlayback(playback: FamilyPlayback) {
            Task { @MainActor in LivePlayback.shared.hear(playback) }
        }
    }

    private final class News: ServerNewsListener, @unchecked Sendable {
        let tell: @Sendable (Int64, Bool) -> Void
        init(_ tell: @escaping @Sendable (Int64, Bool) -> Void) { self.tell = tell }
        func onNews(sourceId: Int64, opened: Bool) { tell(sourceId, opened) }
    }

    private final class Progress: FillListener, @unchecked Sendable {
        let tell: @Sendable (FillProgress) -> Void
        init(_ tell: @escaping @Sendable (FillProgress) -> Void) { self.tell = tell }
        func onProgress(progress: FillProgress) { tell(progress) }
    }

    // MARK: The app

    /// The name the other devices show. Without one of its own the system
    /// says "Apple TV 4K (3rd generation) (at 1080p)": only "Apple TV 4K" stays.
    nonisolated static func shortName(_ system: String) -> String {
        let name = system
            .replacingOccurrences(
                of: #"\s*\((at \d+p|[^()]*generation)\)"#, with: "", options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Apple TV" : name
    }

    /// The library is open: the family's sync runs if there is a family.
    func open(_ library: LibraryBrowsing?) async {
        guard service == nil, let library else { return }
        let name = Self.shortName(UIDevice.current.name)
        let made = await Task.detached { () -> LibrarySetup? in
            if library is FixtureLibrary { return FixtureSetup.shared }
            guard let core = library as? CoreLibrary else { return nil }
            do {
                return try CoreSetup(library: core, layout: StorageLayout.appContainer(), name: name)
            } catch {
                print("Setup unavailable: \(error)")
                return nil
            }
        }.value
        await open(service: made)
    }

    func open(service made: LibrarySetup?) async {
        guard service == nil, let made else { return }
        service = made
        made.listen(Changes { [weak self] change in
            Task { @MainActor in await self?.changed(change) }
        } elsewhere: { [weak self] device, item in
            Task { @MainActor in self?.onPlayingElsewhere?(device, item) }
        })
        // In order: «closed» must not overtake the last state, nor
        // «playing» the state of the title that was asked for (EXT-005).
        let queue = DispatchQueue(label: "app.kinolune.tv.remote", qos: .utility)
        RemoteLink.shared.tell = { playing in queue.async { made.tellPlaying(playing) } }
        RemoteLink.shared.answer = { ask, answer in queue.async { made.answer(ask, answer) } }
        LivePlayback.shared.tell = { beat in queue.async { made.beat(beat) } }
        await foreground()
        if fillWhenOpen {
            fillWhenOpen = false
            fill()
        }
    }

    /// LIB-030: the library file was repaired at launch: every folder is
    /// read again (what the damaged tables lost comes back with a scan).
    func fillAfterRepair() {
        guard service != nil else {
            fillWhenOpen = true
            return
        }
        fill()
    }

    func foreground() async {
        guard let service else { return }
        front = true
        devices = await Task.detached {
            service.setForeground(true)
            service.start()
            return service.devices
        }.value
        stopRetrying()
        asked = []
        tried = []
        stoppedByHand = false
        listenToServers()
        await fillMissing()
    }

    /// tvOS suspends the app: the others should not wait for it.
    func background() {
        front = false
        stopRetrying()
        stopChecking()
        news = []
        guard let service else { return }
        line { service.leaveServers() }
        Task.detached {
            service.setForeground(false)
            service.stop()
        }
    }

    private func changed(_ change: FamilyChange) async {
        guard let service else { return }
        if change == .cloudPending {
            onCloudPending?()
            return
        }
        if change == .library {
            await libraryArrived(service)
            return
        }
        devices = await Task.detached { service.devices }.value
        if change == .devices { onFamilyChanged?() }
    }

    /// The core tells of every operation of the sync, a long history is a
    /// thousand of them. The first is shown at once, the rest in rounds.
    private func libraryArrived(_ service: LibrarySetup) async {
        guard !reloading else {
            reloadAgain = true
            return
        }
        reloading = true
        defer { reloading = false }
        while true {
            reloadAgain = false
            devices = await Task.detached { service.devices }.value
            await onLibraryChanged?()
            LivePlayback.shared.libraryReloaded()
            listenToServers()
            await fillArrived()
            // BUG-909: the core fetched the posters of what arrived, and
            // some did not come.
            if !filling, await Task.detached(operation: { service.detailsOwed }).value {
                owed = true
                retryLater()
            }
            guard reloadAgain else { return }
            try? await Task.sleep(for: reloadPause)
        }
    }

    /// A source answers: it is read if it never was (BUG-261). `newly`: it
    /// did not answer before, so a scan tried while its server was off does
    /// not count (BUG-266).
    func answers(source id: Int64, newly: Bool = true) async {
        guard !stoppedByHand else { return }
        // The scan that goes on may have tried it already: the core knows
        // when it ends.
        if filling, current == nil || current == id {
            if newly { answered.insert(id) }
            return
        }
        if newly { asked.remove(id) }
        // Asked for on the Sources page, maybe from its password sheet.
        await fillArrived(covered: false)
    }

    /// A source that another device added, or a scan the app did not finish.
    /// The core names a source whose server did not answer again (BUG-266).
    /// True: no source is left to read.
    @discardableResult
    func fillArrived(covered: Bool? = nil) async -> Bool {
        guard let service else { return false }
        // The core names every source that a check is reading, too.
        guard !(covered ?? isCovered()), !quiet else {
            putOff = true
            return false
        }
        let wasPutOff = putOff
        putOff = false
        let waiting = await Task.detached { service.sourcesToFill() }.value
        if waiting.isEmpty {
            if !owed {
                tries = 0
            } else if wasPutOff {
                // BUG-806: the try for the posters may have been in the way
                // of a video or a check, and nothing else waits for it. It
                // was not made, so it does not count.
                tries = max(0, tries - 1)
                retryLater()
            }
        }
        for id in waiting where asked.insert(id).inserted {
            if tried.insert(id).inserted { retryAnew() }
            fill(source: id)
        }
        return waiting.isEmpty
    }

    /// BUG-806: also the posters and descriptions that a lost network left
    /// out: their sources were read, so the core names none.
    private func fillMissing() async {
        guard await fillArrived(), owed, front, !filling, !stoppedByHand, !isCovered() else { return }
        // One round of tries: a provider that is blocked here looks like a
        // lost network. Later the next check asks it again.
        guard tries <= retryPauses.count else { return }
        fill(source: nil, quiet: true, retrying: true)
    }

    // MARK: Sources that did not answer (BUG-799)

    /// The core says then which ones are still to be read; none: that was
    /// the last try.
    private func retryLater() {
        guard retry == nil, front, !stoppedByHand, let last = retryPauses.last else { return }
        let pause = tries < retryPauses.count ? retryPauses[tries] : last
        tries += 1
        retry = Task { [weak self] in
            guard (try? await Task.sleep(for: pause)) != nil, !Task.isCancelled, let self else { return }
            self.retry = nil
            self.asked = []
            await self.fillMissing()
        }
    }

    private func stopRetrying() {
        retry?.cancel()
        retry = nil
        tries = 0
    }

    /// A source not tried before does not wait as long as the others.
    private func retryAnew() {
        let waits = retry != nil
        stopRetrying()
        if waits { retryLater() }
    }

    /// There may be a way to a server now: another network, our relay.
    func tryAgain() async {
        guard retry != nil || (owed && front && !filling && !stoppedByHand) else { return }
        stopRetrying()
        asked = []
        await fillMissing()
    }

    // MARK: News of the own server (BUG-905)

    /// A film did not open: its file is gone from `source`, whatever kind of
    /// source it is.
    func fileGone(source: Int64) { heard(source: source) }

    /// Also again: the lines that are open stay.
    private func listenToServers() {
        guard let service, front else { return }
        let listener = News { [weak self] source, _ in
            Task { @MainActor in self?.heard(source: source) }
        }
        line { service.listenToServers(listener) }
    }

    /// One after another: leaving and coming back at once must end in
    /// listening.
    private func line(_ work: @escaping @Sendable () -> Void) {
        let before = lining
        lining = Task.detached {
            await before?.value
            work()
        }
    }

    /// A film deleted or added on another device, or something may have been
    /// missed while nobody listened. Also after «Stop»: this is not the scan
    /// that was stopped.
    private func heard(source: Int64) {
        guard front else { return }
        news.insert(source)
        guard !lookingAtNews else { return }
        lookingAtNews = true
        Task {
            await lookAtNews()
            lookingAtNews = false
        }
    }

    /// What went, at once; what came, when the scan that runs lets it.
    private func lookAtNews() async {
        // A server says it several times in a row.
        try? await Task.sleep(for: newsPause)
        while let service, front, let source = news.first {
            // A film plays: after it.
            guard !isCovered() else {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            news.remove(source)
            let gone = await Task.detached(priority: .userInitiated) { try? service.forgetGone(source: source) }.value
            if gone == true { await show() }
            relist(source, service)
        }
    }

    private func relist(_ source: Int64, _ service: LibrarySetup) {
        // One that waits for its turn sees this change too.
        guard relisting.insert(source).inserted else {
            relistAgain.insert(source)
            return
        }
        Task {
            let change = await Task.detached(priority: .utility) { try? service.refresh(source: source) }.value
            relisting.remove(source)
            if relistAgain.remove(source) != nil, front { relist(source, service) }
            guard let change, change.found || change.gone else { return }
            await show()
            if change.found { describe(newOf: source) }
        }
    }

    private func show() async {
        await onLibraryChanged?()
        onNews?()
    }

    /// Titles and posters of the new files, after the run that goes on.
    private func describe(newOf source: Int64) {
        guard undescribed.insert(source).inserted else { return }
        Task {
            while front, filling || isCovered() { try? await Task.sleep(for: .seconds(1)) }
            undescribed.remove(source)
            guard front, !stoppedByHand else { return }
            fill(source: source, quiet: true)
        }
    }

    // MARK: New files (BUG-799)

    private var checkIsDue: Bool {
        guard service != nil, front, !filling, !stoppedByHand, !isCovered() else { return false }
        return checkedAt.map { now().timeIntervalSince($0) >= checkEvery } ?? true
    }

    /// Called every now and then: files come and go on a server without a
    /// word to this Apple TV, so it looks through the sources again.
    func checkAll(hasSources: () async -> Bool = { true }) async {
        if putOff, front, !stoppedByHand { await fillMissing() }
        guard checkIsDue, await hasSources(), checkIsDue else { return }
        fill(source: nil, quiet: true)
    }

    /// A video starts: the check goes on after it.
    func stopChecking() {
        guard filling, quiet else { return }
        stopping = true
        tellStop()
    }

    /// A source got a password here: a try with the one before does not
    /// count (BUG-261), nor does a scan stopped before.
    func passwordChanged(source id: Int64) {
        asked.remove(id)
        stoppedByHand = false
    }

    // MARK: The phone

    /// Shows a code and waits for a phone until ``stopWaiting()``.
    func waitForPhone() {
        guard let service, phoneTask == nil, !isPaired else { return }
        phone = .idle
        phoneTask = Task { [closing] in
            await closing?.value
            guard !Task.isCancelled else { return }
            defer { if !Task.isCancelled { phoneTask = nil } }
            do {
                phone = try await .waiting(Task.detached { try service.offer() }.value)
                while !Task.isCancelled {
                    guard let got = try await Task.detached(operation: { try service.wait() }).value else { continue }
                    phone = .received(got)
                    devices = await Task.detached { service.devices }.value
                    fill()
                    return
                }
            } catch {
                if !Task.isCancelled { phone = .failed(Self.describe(error)) }
            }
        }
    }

    func stopWaiting() {
        phoneTask?.cancel()
        phoneTask = nil
        if case .waiting = phone { phone = .idle }
        guard let service else { return }
        closing = Task.detached { service.cancelOffer() }
    }

    func leaveFamily() async {
        guard let service else { return }
        devices = await Task.detached {
            try? service.leave()
            return service.devices
        }.value
        phone = .idle
    }

    // MARK: A source typed here

    /// nil: added, and its files are being read.
    func add(_ form: NewSourceForm) async -> String? {
        guard let service else { return String(localized: "The library is not open.") }
        do {
            let added = try await Task.detached { try service.add(form) }.value
            guard let id = added.sourceId else { return Self.describe(added.check) }
            listenToServers()
            fill(source: id)
            return nil
        } catch {
            return Self.describe(error)
        }
    }

    func shares(host: String, username: String, password: String) async -> Result<[String], SetupFailure> {
        guard let service else { return .failure(SetupFailure(text: String(localized: "The library is not open."))) }
        return await Task.detached {
            do { return try .success(service.shares(host: host, username: username, password: password)) }
            catch { return .failure(SetupFailure(text: SetupModel.describe(error))) }
        }.value
    }

    struct SetupFailure: Error, Equatable { var text: String }

    // MARK: Reading the files

    /// One scan at a time: what is asked meanwhile follows it.
    func fill(source: Int64? = nil) { fill(source: source, quiet: false) }

    private func fill(source: Int64?, quiet: Bool, retrying: Bool = false) {
        guard let service else { return }
        guard !filling else {
            if self.quiet, source == nil, current == nil, !stopping, !self.retrying {
                // The same scan, now asked for: it is shown.
                self.quiet = false
                report = nil
                progress = latest
                return
            }
            again.insert(source)
            stopChecking()
            return
        }
        filling = true
        self.quiet = quiet
        self.retrying = retrying
        current = source
        stopping = false
        latest = FillProgress(stage: .connecting, files: 0, done: 0, total: 0)
        if source == nil, !retrying { checkedAt = now() }
        if !quiet {
            stoppedByHand = false
            report = nil
            progress = latest
        }
        let listener = Progress { [weak self] step in
            Task { @MainActor in await self?.step(step) }
        }
        Task {
            let result = await Task.detached(priority: .utility) {
                Result {
                    try retrying
                        ? service.describe(listener: listener)
                        : service.fill(source: source, listener: listener)
                }
            }.value
            let hidden = self.quiet
            filling = false
            self.quiet = false
            latest = nil
            progress = nil
            let done = switch result {
            case let .success(read): read
            case let .failure(error):
                FillReport(files: 0, errors: [String(describing: error)], detailsFailed: owed, cancelled: false)
            }
            for error in done.errors {
                Self.logger.error("not read: \(error, privacy: .private)")
            }
            let tryLater = !hidden || self.retrying
            // A video stopped it: on with it after the video.
            if self.retrying, done.cancelled { putOff = true }
            self.retrying = false
            if !done.cancelled { owed = done.detailsFailed }
            if !hidden {
                report = done
            } else if done.cancelled {
                checkedAt = nil
            } else if !owed, source == nil, let old = report, !old.errors.isEmpty {
                // All is read now: the hint about errors goes.
                report = FillReport(files: old.files, errors: [], detailsFailed: false, cancelled: old.cancelled)
            }
            await onLibraryChanged?()
            // A check comes again by itself.
            if tryLater, !done.cancelled, !done.errors.isEmpty { retryLater() }
            if !again.isEmpty {
                let next: Int64? = again.count == 1 ? again.first ?? nil : nil
                again = []
                fill(source: next)
            } else if !answered.isEmpty {
                asked.subtract(answered)
                answered = []
                await fillArrived()
            } else if putOff, !done.cancelled {
                await fillArrived()
            }
        }
    }

    private func step(_ step: FillProgress) async {
        guard filling else { return }
        if stopping { tellStop() }
        // The titles are there before their posters, and the posters before
        // the rest of the files is read.
        let turned = (step.stage == .details) != (latest?.stage == .details)
        latest = step
        if !quiet { progress = step }
        if turned || step.stage == .details { await look(now: turned) }
    }

    /// BUG-902: every title is written as soon as it is known, and the run
    /// may take minutes: the screens show what came so far.
    private func look(now: Bool) async {
        if looking {
            if now { lookAgain = true }
            return
        }
        guard now || ContinuousClock.now >= nextLook else { return }
        looking = true
        defer { looking = false }
        repeat {
            lookAgain = false
            let start = ContinuousClock.now
            await onLibraryChanged?()
            // A large library is read for longer, and not more often.
            let end = ContinuousClock.now
            nextLook = end + max(detailsPause, (end - start) * 5)
        } while lookAgain
    }

    func stopFilling() {
        stopRetrying()
        again = []
        answered = []
        guard filling else { return }
        stopping = true
        stoppedByHand = true
        tellStop()
    }

    private func tellStop() {
        guard let service else { return }
        Task.detached { service.stopFilling() }
    }

    // MARK: Texts

    /// What a person reads. The words of the core are English: they go to
    /// the log only (BUG-734).
    nonisolated static func describe(_ error: Error) -> String {
        logger.error("setup: \(String(describing: error), privacy: .private)")
        switch error {
        case FamilyError.Failed: return String(localized: "Could not connect")
        case FamilyError.AlreadyPaired: return String(localized: "This Apple TV is already set up with your devices.")
        case is FamilyError: return String(localized: "The code is no longer valid.")
        default: return String(localized: "Could not connect. Check the address, the username and the password.")
        }
    }

    nonisolated private static let logger = Logger(subsystem: "app.kinolune.tv", category: "setup")

    static func describe(_ check: PlayCheck) -> String {
        switch check {
        case .ready: return ""
        case .passwordNeeded: return String(localized: "The server did not accept the username or the password.")
        case .unreachable: return String(localized: "The server does not answer. Check the address and that it is on.")
        case .notFound: return String(localized: "There is no such folder on the server.")
        case let .failed(details):
            logger.error("setup: \(details, privacy: .private)")
            return String(localized: "Could not connect")
        }
    }
}

extension Notification.Name {
    /// The player found no file; the object is the id of its source.
    static let mediaFileGone = Notification.Name("app.kinolune.tv.file-gone")
}
