// SPDX-License-Identifier: MPL-2.0
// SYNC-023: the client of our account backend for the Apple TV, the same
// calls as `HttpAccountBackend` of the Flutter app (ADR-0222): signing in on
// a phone with a code from this screen, the account and its Kinolune+, this
// device's key, service tokens and the news of the cloud.
//
// The address comes from the build (`KINOLUNE_ACCOUNT_URL`); without it the
// app has no accounts and sends nothing anywhere.
import Foundation
import PACore

enum AccountProvider: String, Codable, Sendable {
    case apple, google
}

/// `code`: `network`, `unauthorized` (the session is gone), `denied`,
/// `expired`, `server`, `proof_rejected`, `rate_limited`, `not_configured`,
/// or a named error of the backend (`plus_required`, `device_revoked`…).
struct AccountError: Error, Equatable {
    var code: String
}

/// A sign-in the user finishes on another device.
struct SignInPage: Equatable, Sendable {
    var requestID: String
    var url: URL
    /// What the user types on that page, `ABCD-1234`.
    var userCode: String?
    var interval: Duration = .seconds(2)
    var expiresIn: Duration = .seconds(600)
}

struct AccountSession: Equatable, Sendable {
    var token: String
    var accountID: String
}

struct CloudAccount: Codable, Equatable, Sendable {
    var id: String
    var email: String?
    /// The account is banned, and why (SUB-027).
    var banReason: String?
}

/// Kinolune+ of the account as the backend says it.
struct PlusStatus: Codable, Equatable, Sendable {
    var plus = false
    /// End of the paid time; nil with `plus`: no end.
    var until: Date?
    /// Ended a short while ago: the cloud can still be read.
    var cloudReadOnly = false
    /// SUB-028: when a gift ends, or ended, with nothing bought behind it.
    var freeUntil: Date?
}

struct ServiceToken: Equatable, Sendable {
    var token: String
    var expires: Date
}

/// What the backend says on the event stream.
enum CloudEvent: Equatable, Sendable {
    /// How many times the other devices wrote to the cloud.
    case writes(Int64)
    /// SUB-039: the family ids of the other devices that listen now.
    case here([String])
    /// SUB-039: a sealed frame of the remote for this device, its JSON.
    case remote(String)

    /// nil: an event of a newer backend, or a broken one.
    init?(name: String, data: String) {
        switch name {
        case "":
            guard let number = Int64(data) else { return nil }
            self = .writes(number)
        case "here":
            guard let ids = try? JSONDecoder().decode([String].self, from: Data(data.utf8)) else { return nil }
            self = .here(ids)
        case "remote": self = .remote(data)
        default: return nil
        }
    }
}

/// Signs one request with this device's key: method, path and query as sent, body,
/// the bearer token it carries.
typealias RequestProof = @Sendable (String, String, Data, String?) throws -> String

protocol AccountBackend: Sendable {
    var baseURL: URL { get }
    func startSignIn(_ provider: AccountProvider) async throws -> SignInPage
    /// nil: not finished yet.
    func pollSignIn(_ page: SignInPage) async throws -> AccountSession?
    func account(_ token: String) async throws -> CloudAccount
    func plus(_ token: String, proof: RequestProof?) async throws -> PlusStatus
    func registerDevice(_ token: String, publicKey: String, proof: @escaping RequestProof) async throws
    func serviceToken(_ token: String, audience: String, proof: @escaping RequestProof) async throws -> ServiceToken
    /// Tells when another device wrote to the cloud, the first number at
    /// once. With `peer`, this device's id in its family, also who else
    /// listens and the frames of the remote for it (SUB-039).
    func syncEvents(
        _ serviceToken: String, peer: String?, proof: @escaping RequestProof
    ) async throws -> AsyncThrowingStream<CloudEvent, Error>
    /// A sealed frame of the remote for devices away from home; `body` goes
    /// as it is.
    func postRemote(_ serviceToken: String, body: Data, proof: @escaping RequestProof) async throws
    func signOut(_ token: String) async throws
    /// Returns whether a store subscription may still run: only the user can
    /// cancel it there.
    func deleteAccount(_ token: String) async throws -> Bool
}

struct HTTPAccountBackend: AccountBackend {
    let baseURL: URL
    private let session: URLSession
    /// The backend says something at least every 20 s.
    private static let silence: TimeInterval = 50

    init(baseURL: URL, configuration: URLSessionConfiguration = .ephemeral) {
        self.baseURL = baseURL
        configuration.timeoutIntervalForRequest = 30
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// The backend of this build; nil: none.
    static func ofBuild(_ info: [String: Any]? = Bundle.main.infoDictionary) -> HTTPAccountBackend? {
        guard let text = info?["KinoluneAccountURL"] as? String, let url = URL(string: text), isAllowed(url) else {
            return nil
        }
        return HTTPAccountBackend(baseURL: url)
    }

    /// Whether `url` may carry account tokens: HTTPS, or this very device.
    static func isAllowed(_ url: URL) -> Bool {
        guard let host = url.host(), !host.isEmpty else { return false }
        if url.scheme == "https" { return true }
        return url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host)
    }

    /// A token must not follow a redirect to somewhere else.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest _: URLRequest
        ) async -> URLRequest? { nil }
    }

    // MARK: Requests

    private func request(
        _ method: String, _ path: String, query: [URLQueryItem] = [], token: String?, body: Data?,
        proof: RequestProof?
    ) throws -> URLRequest {
        var url = baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let proof {
            let target = url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
            let signed = try proof(method, target, body ?? Data(), token)
            request.setValue(signed, forHTTPHeaderField: "Kinolune-Proof")
        }
        return request
    }

    private func send(
        _ method: String, _ path: String, token: String? = nil, body: [String: String]? = nil,
        proof: RequestProof? = nil
    ) async throws -> (Int, [String: Any]) {
        let body = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await send(request(method, path, token: token, body: body, proof: proof))
    }

    private func send(_ request: URLRequest) async throws -> (Int, [String: Any]) {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch { throw Self.network(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200 ... 299).contains(status) else { throw Self.refusal(status, json?["error"] as? String) }
        return (status, json ?? [:])
    }

    private static func network(_ error: Error) -> Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        return AccountError(code: "network")
    }

    /// Errors of the backend the app handles by name.
    private static let named: Set = [
        "device_revoked", "device_unknown", "device_key_taken", "device_limit", "plus_required", "read_only",
        "service_not_ready", "session_device_bound", "account_banned",
    ]

    static func refusal(_ status: Int, _ code: String?) -> AccountError {
        if let code {
            // A refused proof (a wrong clock) is not a lost session.
            if code.hasPrefix("proof_") { return AccountError(code: "proof_rejected") }
            if named.contains(code) { return AccountError(code: code) }
            if code == "device_rotation_limit" { return AccountError(code: "rate_limited") }
        }
        switch status {
        case 401: return AccountError(code: "unauthorized")
        case 403: return AccountError(code: "denied")
        case 410: return AccountError(code: "expired")
        case 429: return AccountError(code: "rate_limited")
        case 503: return AccountError(code: "not_configured")
        default: return AccountError(code: "server")
        }
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }

    private static func text(_ value: Any?) throws -> String {
        guard let text = value as? String, !text.isEmpty else { throw AccountError(code: "server") }
        return text
    }

    // MARK: Calls

    func startSignIn(_ provider: AccountProvider) async throws -> SignInPage {
        let (_, j) = try await send("POST", "v1/auth/\(provider.rawValue)/browser", body: [:])
        guard let url = try URL(string: Self.text(j["url"])), Self.isAllowed(url) else {
            throw AccountError(code: "server")
        }
        // Only a short plain code reaches the screen.
        let code = (j["user_code"] as? String).flatMap {
            $0.wholeMatch(of: /[A-Z0-9]{2,8}(-[A-Z0-9]{2,8})?/) == nil ? nil : $0
        }
        return try SignInPage(
            requestID: Self.text(j["request_id"]), url: url, userCode: code,
            interval: .seconds(max(1, (j["interval_s"] as? NSNumber)?.intValue ?? 2)),
            expiresIn: .seconds((j["expires_in_s"] as? NSNumber)?.intValue ?? 600)
        )
    }

    func pollSignIn(_ page: SignInPage) async throws -> AccountSession? {
        let (status, j) = try await send("POST", "v1/auth/browser/poll", body: ["request_id": page.requestID])
        if status == 202 { return nil }
        return try AccountSession(token: Self.text(j["session"]), accountID: Self.text(j["account_id"]))
    }

    func account(_ token: String) async throws -> CloudAccount {
        let (_, j) = try await send("GET", "v1/account", token: token)
        let first = (j["identities"] as? [[String: Any]])?.first
        return try CloudAccount(
            id: Self.text(j["account_id"]), email: first?["email"] as? String,
            banReason: (j["ban"] as? [String: Any])?["reason"] as? String
        )
    }

    func plus(_ token: String, proof: RequestProof?) async throws -> PlusStatus {
        let (_, j) = try await send("GET", "v1/entitlement", token: token, proof: proof)
        let plus = j["plan"] as? String == "plus"
        return PlusStatus(
            plus: plus, until: plus ? Self.date(j["until_ms"]) : nil,
            cloudReadOnly: !plus && j["read_only"] as? Bool == true, freeUntil: Self.date(j["free_until_ms"])
        )
    }

    func registerDevice(_ token: String, publicKey: String, proof: @escaping RequestProof) async throws {
        let (_, j) = try await send(
            "POST", "v1/devices", token: token, body: ["public_key": publicKey, "platform": "tvos"], proof: proof
        )
        _ = try Self.text(j["device_id"])
    }

    func serviceToken(_ token: String, audience: String, proof: @escaping RequestProof) async throws -> ServiceToken {
        let (_, j) = try await send("POST", "v1/service-token", token: token, body: ["aud": audience], proof: proof)
        guard let expires = Self.date(j["exp_ms"]) else { throw AccountError(code: "server") }
        return try ServiceToken(token: Self.text(j["token"]), expires: expires)
    }

    func syncEvents(
        _ serviceToken: String, peer: String?, proof: @escaping RequestProof
    ) async throws -> AsyncThrowingStream<CloudEvent, Error> {
        var request = try request(
            "GET", "v1/sync/events", query: peer.map { [URLQueryItem(name: "peer", value: $0)] } ?? [],
            token: serviceToken, body: nil, proof: proof
        )
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = Self.silence
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do { (bytes, response) = try await session.bytes(for: request) } catch { throw Self.network(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var body = Data()
            for try await byte in bytes where body.count < 4096 { body.append(byte) }
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            throw Self.refusal(status, json?["error"] as? String)
        }
        return AsyncThrowingStream { out in
            let reading = Task {
                do {
                    // `lines` leaves out the empty ones: an event is over
                    // after its only line of data.
                    var name = ""
                    for try await line in bytes.lines {
                        if line.hasPrefix("event: ") {
                            name = String(line.dropFirst(7))
                        } else if line.hasPrefix("data: ") {
                            if let event = CloudEvent(name: name, data: String(line.dropFirst(6))) { out.yield(event) }
                            name = ""
                        }
                    }
                    out.finish()
                } catch { out.finish(throwing: Self.network(error)) }
            }
            out.onTermination = { _ in reading.cancel() }
        }
    }

    func postRemote(_ serviceToken: String, body: Data, proof: @escaping RequestProof) async throws {
        var request = try request("POST", "v1/sync/remote", token: serviceToken, body: body, proof: proof)
        // Later the other device would not take it.
        request.timeoutInterval = 8
        _ = try await send(request)
    }

    func signOut(_ token: String) async throws {
        _ = try await send("POST", "v1/auth/logout", token: token)
    }

    func deleteAccount(_ token: String) async throws -> Bool {
        let (_, j) = try await send("DELETE", "v1/account", token: token)
        return j["store_subscription_may_continue"] as? Bool == true
    }
}

/// This device's keys of the cloud accounts (SUB-033). Calls read the
/// Keychain: off the main actor.
protocol DeviceKeys: Sendable {
    func key(of account: String) throws -> CloudDeviceKey
    /// A new key: the backend will not take the old one.
    func rotate(_ account: String) throws -> CloudDeviceKey
    func prove(_ account: String, _ method: String, _ path: String, _ body: Data, _ token: String?) throws -> String
}

/// In the core: the private half never leaves it.
struct CoreDeviceKeys: DeviceKeys {
    func key(of account: String) throws -> CloudDeviceKey { try cloudDeviceKey(accountId: account) }
    func rotate(_ account: String) throws -> CloudDeviceKey { try cloudDeviceKeyRotate(accountId: account) }
    func prove(_ account: String, _ method: String, _ path: String, _ body: Data, _ token: String?) throws -> String {
        try cloudDeviceProve(accountId: account, method: method, path: path, body: body, token: token)
    }
}
