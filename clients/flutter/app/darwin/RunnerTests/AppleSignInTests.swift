// SPDX-License-Identifier: MPL-2.0
// SUB-046: what the window of Sign in with Apple is asked and what it says.
import AuthenticationServices
import Foundation
import ImageIO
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

  @Test("SUB-050: the window gives the link; only a closed one is a cancel")
  func window() {
    let link = URL(string: "kinolune-signin://done?ticket=t")
    #expect(
      AppleSignInBridge.answer(link: link, error: nil)["link"] as? String == link?.absoluteString)
    let closed = ASWebAuthenticationSessionError(.canceledLogin)
    #expect(AppleSignInBridge.answer(link: nil, error: closed)["cancelled"] as? Bool == true)
    let broken = ASWebAuthenticationSessionError(.presentationContextInvalid)
    #expect(AppleSignInBridge.answer(link: nil, error: broken).isEmpty)
  }

  @Test("BUG-447: the button of the system is as round as the page asks")
  @MainActor func button() {
    #expect(AppleSignInButtonFactory.button(["radius": 26.0]).cornerRadius == 26)
    #expect(AppleSignInButtonFactory.button(nil).cornerRadius == 0)
  }

  @Test("BUG-499: the picture of the button has its size, and no size gives none")
  @MainActor func drawn() throws {
    let png = try #require(
      AppleSignInButtonFactory.drawn(["width": 343, "height": 52, "radius": 26, "scale": 2]))
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(picture.width == 686)
    #expect(picture.height == 104)
    #expect(AppleSignInButtonFactory.drawn(nil) == nil)
    #expect(
      AppleSignInButtonFactory.drawn(["width": 0, "height": 52, "radius": 0, "scale": 2]) == nil)
  }

  @Test("BUG-447: the language of the app is told to the system, and only ours is taken back")
  func language() throws {
    let name = "app.kinolune.tests.language"
    let d = try #require(UserDefaults(suiteName: name))
    defer { d.removePersistentDomain(forName: name) }
    d.set(["ru"], forKey: "AppleLanguages")
    AppleSignInBridge.speak(nil, d)
    #expect(d.stringArray(forKey: "AppleLanguages") == ["ru"])
    AppleSignInBridge.speak("uk", d)
    #expect(d.stringArray(forKey: "AppleLanguages") == ["uk"])
    AppleSignInBridge.speak(nil, d)
    #expect(d.persistentDomain(forName: name)?["AppleLanguages"] == nil)
  }
}
