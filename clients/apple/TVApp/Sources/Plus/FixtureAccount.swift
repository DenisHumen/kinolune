// SPDX-License-Identifier: MPL-2.0
// SYNC-023: a made-up account (`-fixture-account`) for UI tests and pictures:
// the «phone» finishes the sign-in after a few seconds. Nothing leaves the
// device.
import Foundation
import PACore

struct FixtureKeys: DeviceKeys {
    func key(of _: String) -> CloudDeviceKey { CloudDeviceKey(publicKey: "made-up", thumbprint: "made-up", created: false) }
    func rotate(_ account: String) -> CloudDeviceKey { key(of: account) }
    func prove(_: String, _: String, _: String, _: Data, _: String?) -> String { "made-up" }
}

final class FixtureAccount: AccountBackend, @unchecked Sendable {
    static let argument = "-fixture-account"
    let baseURL = URL(string: "https://account.invalid")!
    private let lock = NSLock()
    private var polls = 0

    func startSignIn(_: AccountProvider) -> SignInPage {
        lock.withLock { polls = 0 }
        return SignInPage(
            requestID: "made-up", url: URL(string: "https://example.com/sign-in")!, userCode: "ABCD-1234",
            interval: .seconds(1)
        )
    }

    func pollSignIn(_: SignInPage) -> AccountSession? {
        lock.withLock {
            polls += 1
            return polls > 4 ? AccountSession(token: "made-up", accountID: "made-up") : nil
        }
    }

    func account(_: String) -> CloudAccount { CloudAccount(id: "made-up", email: "viewer@example.com") }
    func plus(_: String, proof _: RequestProof?) -> PlusStatus {
        PlusStatus(plus: true, until: Date(timeIntervalSinceNow: 200 * 86400))
    }

    func registerDevice(_: String, publicKey _: String, proof _: RequestProof) {}
    func serviceToken(_: String, audience _: String, proof _: RequestProof) -> ServiceToken {
        ServiceToken(token: "made-up", expires: Date(timeIntervalSinceNow: 900))
    }

    func syncEvents(_: String, peer _: String?, proof _: RequestProof) -> AsyncThrowingStream<CloudEvent, Error> {
        AsyncThrowingStream { $0.yield(.writes(1)) }
    }

    func postRemote(_: String, body _: Data, proof _: RequestProof) {}

    func signOut(_: String) {}
    func deleteAccount(_: String) -> Bool { true }
}
