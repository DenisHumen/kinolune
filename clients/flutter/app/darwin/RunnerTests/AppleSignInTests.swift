// SPDX-License-Identifier: MPL-2.0
// SUB-046: what the window of Sign in with Apple is asked and what it says.
import AuthenticationServices
import Foundation
import Testing

#if os(macOS)
  @testable import Kinolune
#else
  @testable import Runner
#endif

@Suite("Sign in with Apple")
struct AppleSignInTests {
  @Test("the nonce goes to Apple as its SHA-256, as the backend expects it")
  func hashedNonce() {
    #expect(
      AppleSignInBridge.hashed("abc")
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  @Test("only Apple's own cancel is a cancel; anything else goes to the browser")
  func errors() {
    let cancel = AppleSignInBridge.answer(to: ASAuthorizationError(.canceled))
    #expect(cancel["cancelled"] as? Bool == true)
    for code in [ASAuthorizationError.unknown, .failed, .notHandled, .invalidResponse] {
      #expect(AppleSignInBridge.answer(to: ASAuthorizationError(code)).isEmpty)
    }
    #expect(AppleSignInBridge.answer(to: NSError(domain: "x", code: 1001)).isEmpty)
  }
}
