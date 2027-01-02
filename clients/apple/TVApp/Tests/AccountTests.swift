// SPDX-License-Identifier: MPL-2.0
// SYNC-023: the Kinolune+ account and the cloud sync of the Apple TV against
// a made-up backend behind URLSession: the calls themselves, no network.
import PACore
import XCTest

@testable import TVApp

/// The backend: answers are set per path, requests are kept.
final class FakeAccountServer: URLProtocol {
    struct Answer {
        var status = 200
        var body = "{}"
        /// No answer comes, as without a network.
        var lost = false
    }

    struct Seen {
        var method: String
        var path: String
        var token: String?
        var proof: String?
        var body: [String: String]
        var query: String?
        var raw = ""
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var answers: [String: [Answer]] = [:]
    private nonisolated(unsafe) static var log: [Seen] = []

    static func reset() { lock.withLock { (answers, log) = ([:], []) } }
    /// Answers in order; the last one stays.
    static func answer(_ call: String, _ list: Answer...) { lock.withLock { answers[call] = list } }
    static var seen: [Seen] { lock.withLock { log } }
    static func count(_ call: String) -> Int { seen.filter { "\($0.method) \($0.path)" == call }.count }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: 4096), n > 0 { body.append(contentsOf: buffer[..<n]) }
        }
        let url = request.url!
        let method = request.httpMethod ?? ""
        let answer = Self.lock.withLock { () -> Answer? in
            Self.log.append(Seen(
                method: method, path: url.path(),
                token: request.value(forHTTPHeaderField: "Authorization"),
                proof: request.value(forHTTPHeaderField: "Kinolune-Proof"),
                body: (try? JSONDecoder().decode([String: String].self, from: body)) ?? [:],
                query: url.query(), raw: String(decoding: body, as: UTF8.self)
            ))
            let call = "\(method) \(url.path())"
            guard let list = Self.answers[call], let first = list.first else { return nil }
            if list.count > 1 { Self.answers[call] = Array(list.dropFirst()) }
            return first
        }
        guard let answer, !answer.lost else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Keys without the Keychain; a proof says what it signed.
private final class Keys: DeviceKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var number = 1
    var current: Int { lock.withLock { number } }
    func key(of _: String) -> CloudDeviceKey {
        let n = current
        return CloudDeviceKey(publicKey: "key\(n)", thumbprint: "print\(n)", created: false)
    }

    func rotate(_ account: String) -> CloudDeviceKey {
        lock.withLock { number += 1 }
        return key(of: account)
    }

    func prove(_ account: String, _ method: String, _ path: String, _ body: Data, _ token: String?) -> String {
        "\(account) \(method) \(path) \(body.count) \(token ?? "")"
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: String?
    var value: String? {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }
}

@MainActor
final class AccountTests: XCTestCase {
    private let box = Box()
    private let keys = Keys()

    override func setUp() async throws { FakeAccountServer.reset() }

    private func model(pauses: [Duration] = [.seconds(60)], endPause: TimeInterval = 60) -> AccountModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeAccountServer.self]
        let backend = HTTPAccountBackend(baseURL: URL(string: "https://account.invalid")!, configuration: configuration)
        let box = box
        return AccountModel(
            backend: backend, keys: keys,
            store: SessionStore(load: { box.value }, save: { box.value = $0 }),
            pauses: pauses, endPause: endPause
        )
    }

    private func until(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0 ..< 300 where !ok() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(ok(), what)
    }

    /// A backend with a Kinolune+ account.
    private func plus(_ entitlement: String = #"{"plan":"plus","until_ms":4102444800000}"#) {
        FakeAccountServer.answer("POST /v1/auth/apple/browser", .init(
            body: #"{"request_id":"r1","url":"https://account.invalid/s","user_code":"ABCD-1234","interval_s":1}"#
        ))
        FakeAccountServer.answer(
            "POST /v1/auth/browser/poll", .init(status: 202), .init(body: #"{"session":"s1","account_id":"a1"}"#)
        )
        FakeAccountServer.answer("GET /v1/account", .init(
            body: #"{"account_id":"a1","identities":[{"provider":"apple","email":"viewer@example.com"}]}"#
        ))
        FakeAccountServer.answer("POST /v1/devices", .init(body: #"{"device_id":"d1","thumbprint":"print1"}"#))
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: entitlement))
        FakeAccountServer.answer("POST /v1/service-token", .init(body: #"{"token":"t1","aud":"sync","exp_ms":4102444800000}"#))
    }

    private func signedIn() async throws -> AccountModel {
        let account = model()
        account.signIn(.apple)
        try await until("signed in") { account.phase == .signedIn && !account.busy }
        return account
    }

    /// SUB-047: the end of a gift, also after it; a saved state of an older
    /// build has none.
    func testTheEndOfAGiftIsRead() async throws {
        plus(#"{"plan":"free","free_until_ms":1800000000000}"#)
        let account = try await signedIn()
        XCTAssertEqual(account.plus.freeUntil, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertFalse(account.plus.plus)
        let old = try JSONDecoder().decode(PlusStatus.self, from: Data(#"{"plus":true,"cloudReadOnly":false}"#.utf8))
        XCTAssertNil(old.freeUntil)
    }

    func testASignInOnThePhoneBringsKinolunePlus() async throws {
        plus()
        let account = model()
        XCTAssertFalse(account.entitlements.allows(.cloudSync))
        account.signIn(.apple)
        try await until("the code") { if case .waiting = account.phase { true } else { false } }
        guard case let .waiting(page) = account.phase else { return }
        XCTAssertEqual(page.userCode, "ABCD-1234")
        try await until("signed in") { account.phase == .signedIn && !account.busy }
        XCTAssertNil(account.error)
        XCTAssertEqual(account.account?.email, "viewer@example.com")
        XCTAssertTrue(account.entitlements.allows(.cloudSync))
        XCTAssertTrue(account.cloudAllowed)
        // The device is registered with a proof over this very request.
        let device = try XCTUnwrap(FakeAccountServer.seen.first { $0.path == "/v1/devices" })
        XCTAssertEqual(device.body, ["public_key": "key1", "platform": "tvos"])
        XCTAssertEqual(device.token, "Bearer s1")
        XCTAssertTrue(try XCTUnwrap(device.proof).hasPrefix("a1 POST /v1/devices "))
        XCTAssertNotNil(FakeAccountServer.seen.first { $0.path == "/v1/entitlement" }?.proof)
        // Two at once ask once; the token is kept.
        async let one = account.cloudToken()
        async let two = account.cloudToken()
        let tokens = try await [one, two]
        XCTAssertEqual(tokens, ["t1", "t1"])
        _ = try await account.cloudToken()
        XCTAssertEqual(FakeAccountServer.count("POST /v1/service-token"), 1)

        // The next launch has the session, also without a network, and does
        // not register the device again.
        try await until("kept") { self.box.value?.contains("print1") == true }
        FakeAccountServer.reset()
        let later = model()
        await later.start()
        XCTAssertEqual(later.phase, .signedIn)
        XCTAssertEqual(later.error, "network")
        XCTAssertTrue(later.cloudAllowed)
        plus()
        await later.refresh()
        XCTAssertNil(later.error)
        XCTAssertEqual(FakeAccountServer.count("POST /v1/devices"), 0)
    }

    /// SUB-053: its own token; the one of the cloud stays.
    func testTheTokenForOurRelayIsItsOwn() async throws {
        plus()
        FakeAccountServer.answer(
            "POST /v1/service-token", .init(body: #"{"token":"t1","aud":"sync","exp_ms":4102444800000}"#),
            .init(body: #"{"token":"t2","aud":"relay","exp_ms":4102444800000}"#)
        )
        let account = try await signedIn()
        let sync = try await account.cloudToken()
        let relay = try await account.relayToken()
        let again = try await account.cloudToken()
        XCTAssertEqual([sync, relay, again], ["t1", "t2", "t1"])
        let asked = FakeAccountServer.seen.filter { $0.path == "/v1/service-token" }
        XCTAssertEqual(asked.map { $0.body["aud"] }, ["sync", "relay"])
        XCTAssertNotNil(asked.last?.proof)
        await account.signOut()
        do {
            _ = try await account.relayToken()
            XCTFail("signed out")
        } catch let e as AccountError { XCTAssertEqual(e.code, "not_configured") }
    }

    func testAnEndedSubscriptionOnlyReadsTheCloud() async throws {
        plus(#"{"plan":"free","read_only":true}"#)
        let account = try await signedIn()
        XCTAssertFalse(account.entitlements.allows(.cloudSync))
        XCTAssertTrue(account.cloudAllowed)
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: #"{"plan":"free"}"#))
        await account.refresh()
        XCTAssertFalse(account.cloudAllowed)
    }

    func testARemovedDeviceComesBackWithANewKey() async throws {
        plus()
        FakeAccountServer.answer(
            "GET /v1/entitlement", .init(status: 403, body: #"{"error":"device_revoked"}"#),
            .init(body: #"{"plan":"plus"}"#)
        )
        let account = try await signedIn()
        XCTAssertEqual(keys.current, 2)
        XCTAssertEqual(FakeAccountServer.seen.filter { $0.path == "/v1/devices" }.map { $0.body["public_key"] }, ["key1", "key2"])
        XCTAssertTrue(account.entitlements.allows(.cloudSync), "without an end")
    }

    func testALostSessionSignsOutButARefusedProofDoesNot() async throws {
        plus()
        let account = try await signedIn()
        FakeAccountServer.answer("GET /v1/account", .init(status: 401, body: #"{"error":"proof_expired"}"#))
        await account.refresh()
        XCTAssertEqual(account.phase, .signedIn)
        XCTAssertEqual(account.error, "proof_rejected")
        FakeAccountServer.answer("GET /v1/account", .init(status: 401))
        await account.refresh()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertEqual(account.error, "unauthorized")
        XCTAssertFalse(account.entitlements.allows(.cloudSync))
        try await until("forgotten") { self.box.value == nil }
    }

    /// BUG-727: nobody presses anything after the sign-in.
    func testALostAnswerAfterTheSignInIsAskedForAgain() async throws {
        for call in ["GET /v1/account", "POST /v1/devices", "GET /v1/entitlement"] {
            FakeAccountServer.reset()
            plus()
            let good = switch call {
            case "GET /v1/account": #"{"account_id":"a1"}"#
            case "POST /v1/devices": #"{"device_id":"d1","thumbprint":"print1"}"#
            default: #"{"plan":"plus","until_ms":4102444800000}"#
            }
            FakeAccountServer.answer(call, .init(status: 500), .init(status: 500), .init(body: good))
            let account = model(pauses: [.milliseconds(50)])
            let cloud = CloudSync(account: account, pace: pace)
            let service = FixtureSetup(hasPhone: false)
            service.accountAnswer = .joined
            await cloud.open(service)
            account.signIn(.apple)
            try await until("joined after \(call)") { cloud.step == .joined }
            XCTAssertNil(account.error)
            XCTAssertEqual(FakeAccountServer.count(call), 3, call)
            // And then it is quiet.
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(FakeAccountServer.count(call), 3, call)
            await cloud.setEnabled(false)
            await account.signOut()
        }
    }

    /// BUG-801: the period ends while the app is open, and the renewal comes late.
    func testARenewedSubscriptionIsNoticed() async throws {
        plus()
        let account = model(endPause: 0.05)
        account.signIn(.apple)
        try await until("signed in") { account.phase == .signedIn && !account.busy }
        let end = Int64(Date().addingTimeInterval(0.3).timeIntervalSince1970 * 1000)
        let call = "GET /v1/entitlement"
        FakeAccountServer.answer(
            call, .init(body: #"{"plan":"plus","until_ms":\#(end)}"#), .init(body: #"{"plan":"free"}"#),
            .init(body: #"{"plan":"plus","until_ms":4102444800000}"#)
        )
        await account.refresh()
        XCTAssertTrue(account.cloudAllowed)
        let asked = FakeAccountServer.count(call)
        try await until("ended") { !account.cloudAllowed }
        try await until("renewed") { account.cloudAllowed }
        XCTAssertEqual(FakeAccountServer.count(call), asked + 2)
        // And then it is quiet.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(FakeAccountServer.count(call), asked + 2)
        await account.signOut()
    }

    /// A subscription that is over is not asked about for ever.
    func testAnEndedSubscriptionIsAskedAboutAFewTimes() async throws {
        plus()
        let account = model(endPause: 0.02)
        account.signIn(.apple)
        try await until("signed in") { account.phase == .signedIn && !account.busy }
        let end = Int64(Date().addingTimeInterval(0.1).timeIntervalSince1970 * 1000)
        let call = "GET /v1/entitlement"
        FakeAccountServer.answer(call, .init(body: #"{"plan":"plus","until_ms":\#(end)}"#), .init(body: #"{"plan":"free"}"#))
        await account.refresh()
        let asked = FakeAccountServer.count(call)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(FakeAccountServer.count(call), asked + 7)
        await account.signOut()
    }

    /// BUG-727: the same for a registration lost long after the sign-in.
    func testALostNewRegistrationIsAskedForAgain() async throws {
        for why in ["device_revoked", "device_unknown"] {
            FakeAccountServer.reset()
            plus()
            let account = model(pauses: [.milliseconds(50)])
            account.signIn(.apple)
            try await until("signed in") { account.phase == .signedIn && !account.busy }
            XCTAssertNil(account.error)
            FakeAccountServer.answer(
                "GET /v1/entitlement", .init(status: 403, body: "{\"error\":\"\(why)\"}"),
                .init(body: #"{"plan":"plus","until_ms":4102444800000}"#)
            )
            FakeAccountServer.answer("POST /v1/devices", .init(lost: true), .init(body: #"{"device_id":"d1"}"#))
            await account.refresh()
            XCTAssertEqual(account.error, "network")
            try await until("registered after \(why)") { account.error == nil && !account.busy }
            XCTAssertEqual(FakeAccountServer.count("POST /v1/devices"), 3, why)
            let token = try await account.cloudToken()
            XCTAssertEqual(token, "t1")
            // And then it is quiet.
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(FakeAccountServer.count("POST /v1/devices"), 3, why)
            await account.signOut()
        }
    }

    func testBeforeTheFirstAnswerNobodyIsWithoutASubscription() async throws {
        plus(#"{"plan":"free"}"#)
        FakeAccountServer.answer(
            "GET /v1/account", .init(status: 500), .init(body: #"{"account_id":"a1"}"#)
        )
        let account = try await signedIn()
        XCTAssertEqual(account.error, "server")
        XCTAssertFalse(account.checked)
        await account.refresh()
        XCTAssertTrue(account.checked)
        XCTAssertFalse(account.cloudAllowed)
        await account.signOut()
        XCTAssertFalse(account.checked)
    }

    func testAnEmptyHomeSaysWhatTheAccountWaitsFor() {
        for step in [FamilyAccount.off, .removed, .unsupported] {
            XCTAssertNotNil(AccountView.held(step, synced: true))
            XCTAssertEqual(AccountView.homeLine(step, later: true, synced: true), AccountView.held(step, synced: true))
        }
        for step in [FamilyAccount.ask, .separate] {
            XCTAssertNil(AccountView.held(step, synced: true), "a question of its own")
            XCTAssertNotNil(AccountView.homeLine(step, later: false, synced: true))
            XCTAssertNil(AccountView.homeLine(step, later: true, synced: true), "said «Not now»")
            XCTAssertTrue(AccountView.isAsked(step, later: false, synced: true))
        }
        XCTAssertTrue(AccountView.isAsked(.removed, later: false, synced: true))
        XCTAssertFalse(AccountView.isAsked(.off, later: false, synced: true))
        let quiet: [FamilyAccount?] = [nil, .ready, .joined, .created, .waiting]
        for step in quiet {
            XCTAssertNil(AccountView.homeLine(step, later: false, synced: true))
        }
        // Perhaps only the switch here is off: the text names it, Home leads to it.
        XCTAssertNotEqual(AccountView.held(.off, synced: false), AccountView.held(.off, synced: true))
        XCTAssertEqual(AccountView.homeLine(.off, later: false, synced: false), AccountView.held(.off, synced: false))
        XCTAssertTrue(AccountView.isAsked(.off, later: false, synced: false))
    }

    /// BUG-727: the switch was off here at the start, so the core did not join.
    func testTurningTheCloudSyncOnJoins() async throws {
        plus()
        let account = try await signedIn()
        let cloud = CloudSync(account: account, pace: pace)
        let service = FixtureSetup(hasPhone: false)
        service.accountAnswer = .off
        await cloud.open(service)
        XCTAssertEqual(cloud.step, .off)
        service.accountAnswer = .joined
        await cloud.setEnabled(true)
        XCTAssertEqual(cloud.step, .joined)
        XCTAssertTrue(cloud.status.enabled)
        await cloud.setEnabled(false)
        XCTAssertFalse(cloud.status.enabled)
    }

    /// BUG-798: linked at home before the sign-in, or closed right after it
    /// joined: the core answers «ready», and the cloud was never switched on.
    func testReadyTurnsTheCloudSyncOn() async throws {
        plus()
        let account = try await signedIn()
        let cloud = CloudSync(account: account, pace: pace)
        let service = FixtureSetup(hasPhone: false, paired: true)
        service.accountAnswer = .ready
        await cloud.open(service)
        XCTAssertEqual(cloud.step, .ready)
        XCTAssertTrue(cloud.status.enabled)
        XCTAssertGreaterThanOrEqual(service.rounds, 1)
        await cloud.setEnabled(false)
        XCTAssertFalse(cloud.status.enabled)
        cloud.hide()

        // On already: no round beyond the one of every start.
        let again = CloudSync(account: account, pace: pace)
        let on = FixtureSetup(hasPhone: false)
        _ = on.setCloudSync(true)
        on.accountAnswer = .ready
        await again.open(on)
        XCTAssertEqual(again.step, .ready)
        XCTAssertEqual(on.rounds, 1)
        await again.setEnabled(false)

        // Switched off by the person: it stays so.
        let kept = CloudSync(account: account, pace: pace)
        let off = FixtureSetup(hasPhone: false, paired: true)
        off.accountAnswer = .off
        await kept.open(off)
        XCTAssertFalse(kept.status.enabled)
        XCTAssertEqual(off.rounds, 0)
        kept.hide()
    }

    /// BUG-798: a lost first step is said, and it goes away by itself.
    func testALostAccountStepIsSaid() async throws {
        plus()
        FakeAccountServer.answer("POST /v1/service-token", .init(status: 500))
        let account = try await signedIn()
        let cloud = CloudSync(
            account: account, pace: .init(every: .seconds(60), look: .milliseconds(50), retry: .milliseconds(100))
        )
        let service = FixtureSetup(hasPhone: false)
        service.accountAnswer = .joined
        await cloud.open(service)
        XCTAssertNil(cloud.step)
        XCTAssertTrue(cloud.joinFailed)
        plus()
        try await until("joined") { cloud.step == .joined && cloud.status.enabled }
        XCTAssertFalse(cloud.joinFailed)
        XCTAssertFalse(cloud.roundFailed)
        await cloud.setEnabled(false)
    }

    func testTheTextsWhileItJoins() {
        let failed = AccountView.joinLine(nil, joining: true, failed: true)
        let runs = AccountView.joinLine(nil, joining: true, failed: false)
        XCTAssertNotNil(failed)
        XCTAssertNotNil(runs)
        XCTAssertNotEqual(failed, runs)
        XCTAssertNil(AccountView.joinLine(nil, joining: false, failed: false))
        XCTAssertNil(AccountView.joinLine(.ready, joining: true, failed: true), "the step is known")
        // No «from your phone» while nothing has to be done there.
        var unpaired = CloudSync.off
        unpaired.enabled = true
        unpaired.lastError = "unpaired"
        XCTAssertEqual(AccountView.text(of: unpaired, blocked: nil, busy: false, joining: failed), failed)
        XCTAssertNotEqual(AccountView.text(of: unpaired, blocked: nil, busy: false), failed)
    }

    func testARemovedAppleTVJoinsAgainWhenTold() async throws {
        plus()
        let account = try await signedIn()
        let cloud = CloudSync(account: account, pace: pace)
        let service = FixtureSetup(hasPhone: false)
        service.accountAnswer = .removed
        await cloud.open(service)
        XCTAssertEqual(cloud.step, .removed)
        XCTAssertEqual(service.forgiven, 0)
        service.accountAnswer = .joined
        await cloud.signedIn()
        XCTAssertEqual(service.forgiven, 1)
        XCTAssertEqual(cloud.step, .joined)
        await cloud.setEnabled(false)
    }

    func testABannedAccountHasNoCloud() async throws {
        plus()
        FakeAccountServer.answer("GET /v1/account", .init(body: #"{"account_id":"a1","ban":{"reason":"made up"}}"#))
        let account = try await signedIn()
        XCTAssertEqual(account.account?.banReason, "made up")
        XCTAssertFalse(account.cloudAllowed)
        XCTAssertFalse(account.entitlements.allows(.cloudSync))
    }

    /// BUG-800: the page with the code outlives a backend that restarts.
    func testAPassingAnswerKeepsTheCodeOnTheScreen() async throws {
        plus()
        let poll = "POST /v1/auth/browser/poll"
        FakeAccountServer.answer(
            poll, .init(status: 503), .init(status: 502), .init(status: 429),
            .init(body: #"{"session":"s1","account_id":"a1"}"#)
        )
        let account = model()
        account.signIn(.apple)
        try await until("the third answer") { FakeAccountServer.count(poll) == 3 }
        guard case .waiting = account.phase else { return XCTFail("the code is gone") }
        try await until("signed in") { account.phase == .signedIn && !account.busy }
        XCTAssertNil(account.error)
        XCTAssertEqual(FakeAccountServer.count("POST /v1/auth/apple/browser"), 1, "the same page")
    }

    func testARefusalEndsTheSignIn() async throws {
        plus()
        FakeAccountServer.answer("POST /v1/auth/browser/poll", .init(status: 403))
        let account = model()
        account.signIn(.apple)
        try await until("refused") { account.error == "denied" }
        XCTAssertEqual(account.phase, .signedOut)
    }

    func testLeavingTheScreenStopsTheSignIn() async throws {
        plus()
        FakeAccountServer.answer("POST /v1/auth/browser/poll", .init(status: 202))
        let account = model()
        account.signIn(.apple)
        try await until("the code") { if case .waiting = account.phase { true } else { false } }
        account.cancelSignIn()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertNil(account.error)
        // And the user may begin again at once.
        plus()
        account.signIn(.apple)
        try await until("signed in") { account.phase == .signedIn }
    }

    func testDeletingNeedsAnAnswer() async throws {
        plus()
        let account = try await signedIn()
        await account.deleteAccount()
        XCTAssertEqual(account.phase, .signedIn, "no network")
        XCTAssertEqual(account.error, "network")
        FakeAccountServer.answer("DELETE /v1/account", .init(body: #"{"store_subscription_may_continue":true}"#))
        await account.deleteAccount()
        XCTAssertEqual(account.phase, .signedOut)
        XCTAssertTrue(account.storeSubscriptionMayContinue)
    }

    func testAccountTokensGoOverHTTPSOnly() {
        func backend(_ url: String) -> HTTPAccountBackend? { .ofBuild(["KinoluneAccountURL": url]) }
        XCTAssertNotNil(backend("https://account.example.com"))
        XCTAssertNotNil(backend("http://127.0.0.1:8650"))
        XCTAssertNil(backend("http://account.example.com"))
        XCTAssertNil(backend(""))
        XCTAssertNil(HTTPAccountBackend.ofBuild([:]))
        // The tests build has none: no accounts, no requests.
        XCTAssertNil(HTTPAccountBackend.ofBuild())
        XCTAssertEqual(AccountModel.ofApp().phase, .unavailable)
    }

    // MARK: The cloud

    private let pace = CloudSync.Pace(every: .seconds(60), settle: .milliseconds(100), retry: .milliseconds(100))

    func testRoundsRunWhenThereIsAReason() async throws {
        plus()
        FakeAccountServer.answer("GET /v1/sync/events", .init(body: ": hello\n\ndata: 7\n\n"))
        let account = model()
        let cloud = CloudSync(account: account, pace: pace)
        let service = FixtureSetup(hasPhone: false)
        await cloud.open(service)
        account.signIn(.apple)
        try await until("signed in") { account.phase == .signedIn && !account.busy }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.rounds, 0, "off until the user turns it on")
        XCTAssertFalse(cloud.isListening)

        await cloud.setEnabled(true)
        XCTAssertGreaterThanOrEqual(service.rounds, 1)
        XCTAssertNil(cloud.blocked)
        try await until("the news are open") { FakeAccountServer.count("GET /v1/sync/events") > 0 }
        try await until("a round for the news") { service.rounds >= 2 }
        XCTAssertEqual(FakeAccountServer.seen.first { $0.path == "/v1/sync/events" }?.token, "Bearer t1")
        // The same number again is no news.
        let before = service.rounds
        try await until("the news again") { FakeAccountServer.count("GET /v1/sync/events") > 1 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.rounds, before)

        cloud.changed()
        cloud.changed()
        try await until("a round for the change") { service.rounds == before + 1 }

        cloud.hide()
        XCTAssertFalse(cloud.isListening)
        cloud.resume()
        try await until("a round in front") { service.rounds == before + 2 }
        await cloud.setEnabled(false)
        cloud.changed()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(service.rounds, before + 2)
        XCTAssertFalse(cloud.isListening)
    }

    func testAFailedRoundIsTriedAgain() async throws {
        plus()
        let account = try await signedIn()
        let cloud = CloudSync(account: account, pace: pace)
        let service = FixtureSetup(hasPhone: false)
        service.cloudError = "unavailable"
        await cloud.open(service)
        await cloud.setEnabled(true)
        XCTAssertEqual(cloud.status.lastError, "unavailable")
        try await until("again and again") { service.rounds >= 3 }
        service.cloudError = nil
        try await until("it worked") { cloud.status.lastError == nil }
        await cloud.setEnabled(false)
    }

    /// BUG-806: nothing sleeps on when the network is back.
    func testTheNetworkComesBack() async throws {
        plus()
        let account = try await signedIn()
        let cloud = CloudSync(
            account: account, pace: .init(every: .seconds(300), settle: .milliseconds(100), retry: .seconds(60))
        )
        let service = FixtureSetup(hasPhone: false)
        service.cloudError = "unavailable"
        await cloud.open(service)
        await cloud.setEnabled(true)
        let news = { FakeAccountServer.count("GET /v1/sync/events") }
        try await until("the news are lost") { news() == 1 }
        let before = service.rounds
        service.cloudError = nil
        cloud.networkChanged()
        try await until("a round at once") { service.rounds == before + 1 && cloud.status.lastError == nil }
        try await until("the news at once") { news() == 2 }

        cloud.hide()
        cloud.networkChanged()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(cloud.isListening, "not in the background")
        XCTAssertEqual(service.rounds, before + 1)
    }

    func testAFailureWaitsForAMinuteAtMost() {
        let cloud = CloudSync(account: model())
        XCTAssertEqual(cloud.backoff(1), .seconds(5))
        XCTAssertEqual(cloud.backoff(2), .seconds(10))
        XCTAssertEqual(cloud.backoff(20), .seconds(60))
    }

    func testWithoutKinolunePlusNothingGoesOut() async throws {
        plus(#"{"plan":"free"}"#)
        let account = try await signedIn()
        let cloud = CloudSync(account: account, pace: pace)
        let service = FixtureSetup(hasPhone: false)
        await cloud.open(service)
        await cloud.setEnabled(true)
        cloud.changed()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(service.rounds, 0)
        XCTAssertEqual(cloud.blocked, "plus_required")
        XCTAssertEqual(FakeAccountServer.count("POST /v1/service-token"), 0)
        XCTAssertFalse(cloud.isListening)
        // Bought on the phone meanwhile.
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: #"{"plan":"plus"}"#))
        await account.refresh()
        try await until("a round at once") { service.rounds >= 1 }
        XCTAssertNil(cloud.blocked)
        await cloud.setEnabled(false)
    }

    // MARK: The remote away from home (SUB-039)

    func testTheRemoteAwayFromHomeNeedsNoCloudSync() async throws {
        plus()
        FakeAccountServer.answer("GET /v1/sync/events", .init(body: """
        : hello

        data: 7

        event: here
        data: ["phone"]

        event: later
        data: {}

        event: here
        data: broken

        event: remote
        data: {"action":"command"}


        """))
        FakeAccountServer.answer("POST /v1/sync/remote", .init(body: #"{"delivered":["phone"]}"#))
        let account = try await signedIn()
        let cloud = CloudSync(account: account, pace: pace)
        let service = FixtureSetup(hasPhone: false, paired: true)
        await cloud.open(service)
        XCTAssertTrue(cloud.isListening)
        try await until("the stream ended") { service.away.count >= 4 }
        XCTAssertEqual(
            Array(service.away.prefix(4)),
            ["allowed true", "here phone", #"frame {"action":"command"}"#, "here "]
        )
        let news = try XCTUnwrap(FakeAccountServer.seen.first { $0.path == "/v1/sync/events" })
        XCTAssertEqual(news.query, "peer=tv")
        XCTAssertTrue(try XCTUnwrap(news.proof).hasPrefix("a1 GET /v1/sync/events?peer=tv 0 "), "signed with the query")
        XCTAssertEqual(service.rounds, 0, "cloud sync is off")

        service.sendAway(#"{"n":1}"#)
        service.sendAway(#"{"n":2}"#)
        try await until("posted") { FakeAccountServer.count("POST /v1/sync/remote") == 2 }
        let posts = FakeAccountServer.seen.filter { $0.path == "/v1/sync/remote" }
        XCTAssertEqual(posts.map(\.raw), [#"{"n":1}"#, #"{"n":2}"#], "as the core made them, in order")
        XCTAssertEqual(posts.first?.token, "Bearer t1")

        cloud.hide()
        XCTAssertFalse(cloud.isListening)
        try await until("nobody is away") { service.away.last == "here " }

        // Kinolune+ ended.
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: #"{"plan":"free"}"#))
        await account.refresh()
        cloud.resume()
        XCTAssertFalse(cloud.isListening)
        try await until("the core knows") { service.away.contains("allowed false") }
    }

    func testTheRemoteAsksNothingWithoutKinolunePlusOrAFamily() async throws {
        plus(#"{"plan":"free"}"#)
        let account = try await signedIn()
        let cloud = CloudSync(account: account, pace: pace)
        await cloud.open(FixtureSetup(hasPhone: false, paired: true))
        XCTAssertFalse(cloud.isListening)

        // Bought, but the only device.
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: #"{"plan":"plus"}"#))
        await account.refresh()
        XCTAssertTrue(cloud.isListening)
        cloud.hide()
        let alone = CloudSync(account: account, pace: pace)
        await alone.open(FixtureSetup(hasPhone: false))
        XCTAssertFalse(alone.isListening)

        // A build without the backend address.
        let none = CloudSync(account: AccountModel(keys: keys), pace: pace)
        await none.open(FixtureSetup(hasPhone: false, paired: true))
        XCTAssertFalse(none.isListening)
    }
}
