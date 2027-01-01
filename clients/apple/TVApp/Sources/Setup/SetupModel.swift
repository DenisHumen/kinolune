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
    private var filling = false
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
    /// Files or profiles came: the screens read the library again.
    var onLibraryChanged: (() async -> Void)?
    /// SYNC-023: own changes wait for the cloud.
    var onCloudPending: (() -> Void)?
    /// The devices of the family, or its key, changed.
    var onFamilyChanged: (() -> Void)?
    /// TV-014: the name of another device and the title it started.
    var onPlayingElsewhere: ((String, String) -> Void)?

    var isPaired: Bool { devices.contains { !$0.thisDevice } }

    init(reloadPause: Duration = .seconds(1)) { self.reloadPause = reloadPause }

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
        devices = await Task.detached {
            service.setForeground(true)
            service.start()
            return service.devices
        }.value
        asked = []
        stoppedByHand = false
        await fillArrived()
    }

    /// tvOS suspends the app: the others should not wait for it.
    func background() {
        guard let service else { return }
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
            await fillArrived()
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
        await fillArrived()
    }

    /// A source that another device added, or a scan the app did not finish.
    /// The core names a source whose server did not answer again (BUG-266).
    func fillArrived() async {
        guard let service else { return }
        let waiting = await Task.detached { service.sourcesToFill() }.value
        for id in waiting where asked.insert(id).inserted { fill(source: id) }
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
    func fill(source: Int64? = nil) {
        guard let service else { return }
        guard !filling else {
            again.insert(source)
            return
        }
        filling = true
        current = source
        stoppedByHand = false
        stopping = false
        report = nil
        progress = FillProgress(stage: .connecting, files: 0, done: 0, total: 0)
        let listener = Progress { [weak self] step in
            Task { @MainActor in await self?.step(step) }
        }
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { try service.fill(source: source, listener: listener) }
            }.value
            filling = false
            progress = nil
            switch result {
            case let .success(done): report = done
            case let .failure(error):
                report = FillReport(files: 0, errors: [String(describing: error)], cancelled: false)
            }
            for error in report?.errors ?? [] {
                Self.logger.error("not read: \(error, privacy: .private)")
            }
            await onLibraryChanged?()
            if !again.isEmpty {
                let next: Int64? = again.count == 1 ? again.first ?? nil : nil
                again = []
                fill(source: next)
            } else if !answered.isEmpty {
                asked.subtract(answered)
                answered = []
                await fillArrived()
            }
        }
    }

    private func step(_ step: FillProgress) async {
        guard filling else { return }
        if stopping { tellStop() }
        // The titles are there before their posters.
        let files = step.stage == .details && progress?.stage != .details
        progress = step
        if files { await onLibraryChanged?() }
    }

    func stopFilling() {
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
