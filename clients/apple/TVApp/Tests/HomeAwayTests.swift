// SPDX-License-Identifier: MPL-2.0
// SUB-053: when the Apple TV asks for our relay to the own servers, against
// the made-up backend of AccountTests and a made-up core.
import PACore
import XCTest

@testable import TVApp

@MainActor
final class HomeAwayTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var opened: [HomeAway] = []

    override func setUp() async throws { FakeAccountServer.reset() }
    override func tearDown() async throws {
        opened.forEach { $0.hide() }
        opened = []
    }

    private func until(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0 ..< 300 where !ok() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(ok(), what)
    }

    private func signedIn(_ entitlement: String = #"{"plan":"plus"}"#) async throws -> AccountModel {
        FakeAccountServer.answer("POST /v1/auth/apple/browser", .init(
            body: #"{"request_id":"r1","url":"https://account.invalid/s","user_code":"ABCD-1234","interval_s":1}"#
        ))
        FakeAccountServer.answer("POST /v1/auth/browser/poll", .init(body: #"{"session":"s1","account_id":"a1"}"#))
        FakeAccountServer.answer("GET /v1/account", .init(body: #"{"account_id":"a1"}"#))
        FakeAccountServer.answer("POST /v1/devices", .init(body: #"{"device_id":"d1"}"#))
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: entitlement))
        FakeAccountServer.answer(
            "POST /v1/service-token", .init(body: #"{"token":"t1","aud":"relay","exp_ms":4102444800000}"#)
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeAccountServer.self]
        let account = AccountModel(
            backend: HTTPAccountBackend(
                baseURL: URL(string: "https://account.invalid")!, configuration: configuration
            ),
            keys: FixtureKeys(), store: SessionStore(load: { nil }, save: { _ in }), pauses: [.seconds(60)]
        )
        account.signIn(.apple)
        try await until("signed in") { account.phase == .signedIn && !account.busy }
        return account
    }

    private func away(
        _ account: AccountModel, retryPauses: [TimeInterval] = HomeAway.retryPauses
    ) -> HomeAway {
        let away = HomeAway(account: account, retryPauses: retryPauses, now: { [unowned self] in clock })
        opened.append(away)
        return away
    }

    private func grants(_ service: FixtureSetup) -> Int { service.relayLog.filter { $0 == "grant" }.count }
    private var tokens: Int { FakeAccountServer.count("POST /v1/service-token") }

    func testWithoutKinolunePlusNothingIsAsked() async throws {
        let account = try await signedIn(#"{"plan":"free"}"#)
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        await away.open(service)
        let forced = await away.grant(force: true)
        XCTAssertFalse(forced)
        away.resume()
        try await until("the core knows") { service.relayLog.contains("allowed false") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Set(service.relayLog), ["allowed false"])
        XCTAssertEqual(tokens, 0)

        // Bought on the phone meanwhile: asked at once.
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: #"{"plan":"plus"}"#))
        await account.refresh()
        try await until("asked at once") { self.grants(service) == 1 }
    }

    func testTheGrantIsAskedTwiceADay() async throws {
        let account = try await signedIn()
        let away = away(account)
        XCTAssertTrue(HomeAway.current === away)
        let service = FixtureSetup(hasPhone: false)
        // BUG-799: each grant is told to those who wait for a server.
        var reachable = 0
        away.onReachable = { reachable += 1 }
        defer { XCTAssertEqual(reachable, 3) }
        await away.open(service)
        let log = service.relayLog
        let told = try XCTUnwrap(log.firstIndex(of: "allowed true"))
        let asked = try XCTUnwrap(log.firstIndex(of: "grant"))
        XCTAssertLessThan(told, asked)
        XCTAssertNil(away.blocked)
        let token = FakeAccountServer.seen.first { $0.path == "/v1/service-token" }
        XCTAssertEqual(token?.body["aud"], "relay")

        clock += 11 * 3600
        let fresh = await away.grant(force: false)
        XCTAssertFalse(fresh)
        XCTAssertEqual(grants(service), 1)
        XCTAssertEqual(tokens, 1)
        let forced = await away.grant(force: true)
        XCTAssertTrue(forced)
        XCTAssertEqual(grants(service), 2)
        clock += 13 * 3600
        let old = await away.grant(force: false)
        XCTAssertTrue(old)
        XCTAssertEqual(grants(service), 3)
    }

    func testARefusedSubscriptionIsLookedUpAgain() async throws {
        let account = try await signedIn()
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        service.relayAnswer = .failure(RelayGrantError.Failed(reason: "plus_required", details: ""))
        let before = FakeAccountServer.count("GET /v1/entitlement")
        await away.open(service)
        XCTAssertEqual(away.blocked, "plus_required")
        try await until("the account is asked") { FakeAccountServer.count("GET /v1/entitlement") > before }
        // And that asks for no other grant.
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(grants(service), 1)
    }

    func testARelayThatIsNotThereIsAskedForAgainLater() async throws {
        let account = try await signedIn()
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        service.relayAnswer = .failure(RelayGrantError.Failed(reason: "relay_not_ready", details: ""))
        await away.open(service)
        XCTAssertEqual(away.blocked, "relay_not_ready")
        service.relayAnswer = .success(RelayGrant(
            servers: 1, url: "https://relay.invalid", expiresMs: nil, told: 0, waiting: 1, refused: nil
        ))
        away.hide()
        away.resume()
        try await until("the next chance") { away.blocked == nil }
        XCTAssertEqual(grants(service), 2)
    }

    /// BUG-806: the internet is gone for a while, the network stays.
    func testAFailedGrantIsAskedAgainUntilItComes() async throws {
        let account = try await signedIn()
        let away = away(account, retryPauses: [0.02, 0.05])
        let service = FixtureSetup(hasPhone: false)
        let granted = service.relayAnswer
        service.relayAnswer = .failure(RelayGrantError.Failed(reason: "unreachable", details: ""))
        await away.open(service)
        try await until("again and again") { self.grants(service) >= 4 }
        service.relayAnswer = granted
        try await until("it came") { away.blocked == nil }
        let asked = grants(service)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(grants(service), asked)
    }

    func testNoGrantIsAskedForInTheBackground() async throws {
        let account = try await signedIn()
        let away = away(account, retryPauses: [0.3])
        let service = FixtureSetup(hasPhone: false)
        service.relayAnswer = .failure(RelayGrantError.Failed(reason: "unreachable", details: ""))
        await away.open(service)
        away.hide()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(grants(service), 1)
    }

    /// BUG-806: the cloud sync hears of a network, not of a grant.
    func testAnotherNetworkIsTold() async throws {
        let account = try await signedIn()
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        var networks = 0
        away.onNetwork = { networks += 1 }
        let granted = service.relayAnswer
        service.relayAnswer = .failure(RelayGrantError.Failed(reason: "unreachable", details: ""))
        await away.open(service)
        service.relayAnswer = granted
        away.networkChanged()
        try await until("it is told") { networks == 1 }
        XCTAssertTrue(service.relayLog.contains("network"), "the core first")
        try await until("asked at once") { away.blocked == nil }
        _ = await away.grant(force: true)
        XCTAssertEqual(networks, 1)
    }

    func testAUsedUpRelayIsLeftAlone() async throws {
        let account = try await signedIn()
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        let reset = Int64(clock.timeIntervalSince1970 * 1000) + 3_600_000
        service.relayAnswer = .success(RelayGrant(
            servers: 1, url: nil, expiresMs: nil, told: 0, waiting: 0,
            refused: RelayRefused(reason: "relay_limit_reached", resetsMs: reset)
        ))
        await away.open(service)
        XCTAssertEqual(away.blocked, "relay_limit_reached")
        clock += 3000
        _ = await away.grant(force: false)
        XCTAssertEqual(grants(service), 1)
        clock += 700
        _ = await away.grant(force: false)
        XCTAssertEqual(grants(service), 2)
    }

    /// An earlier grant does not hold back what comes after a refusal.
    func testARefusalAfterAGrantIsNotForgotten() async throws {
        let account = try await signedIn()
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        let granted = service.relayAnswer
        await away.open(service)
        XCTAssertEqual(grants(service), 1)
        clock += 3600
        let reset = Int64(clock.timeIntervalSince1970 * 1000) + 7_200_000
        service.relayAnswer = .success(RelayGrant(
            servers: 1, url: nil, expiresMs: nil, told: 0, waiting: 0,
            refused: RelayRefused(reason: "relay_limit_reached", resetsMs: reset)
        ))
        _ = await away.grant(force: true)
        XCTAssertEqual(away.blocked, "relay_limit_reached")
        clock += 7201
        service.relayAnswer = granted
        let again = await away.grant(force: false)
        XCTAssertTrue(again)
        XCTAssertNil(away.blocked)
        XCTAssertEqual(grants(service), 3)

        // Nor after a failure on the way.
        service.relayAnswer = .failure(RelayGrantError.Failed(reason: "unreachable", details: ""))
        _ = await away.grant(force: true)
        XCTAssertEqual(away.blocked, "unreachable")
        service.relayAnswer = granted
        away.resume()
        try await until("the next chance") { away.blocked == nil }
        XCTAssertEqual(grants(service), 5)
    }

    /// The server comes with the family after the start.
    func testAServerThatComesLaterIsAskedForAtOnce() async throws {
        let account = try await signedIn()
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        service.relayHomes = []
        await away.open(service)
        await away.sourcesChanged()
        XCTAssertEqual(grants(service), 0)
        XCTAssertEqual(tokens, 0, "nobody to grant")

        service.relayHomes = ["n1"]
        await away.sourcesChanged()
        XCTAssertEqual(grants(service), 1)
        await away.sourcesChanged()
        XCTAssertEqual(grants(service), 1)

        // A second one, although the grant is fresh.
        service.relayHomes = ["n1", "n2"]
        await away.sourcesChanged()
        XCTAssertEqual(grants(service), 2)
        // One less needs nothing.
        service.relayHomes = ["n2"]
        await away.sourcesChanged()
        XCTAssertEqual(grants(service), 2)
    }

    /// Both hear of the account.
    func testTheCloudStillHearsOfTheAccount() async throws {
        let account = try await signedIn()
        let cloud = CloudSync(account: account)
        let away = away(account)
        let service = FixtureSetup(hasPhone: false)
        await cloud.open(service)
        await away.open(service)
        FakeAccountServer.answer("GET /v1/entitlement", .init(body: #"{"plan":"free"}"#))
        await account.refresh()
        try await until("the cloud") { service.away.last == "allowed false" }
        try await until("the relay") { service.relayLog.last == "allowed false" }
        cloud.hide()
    }
}
