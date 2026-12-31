// SPDX-License-Identifier: MPL-2.0
// SUB-046: the system window of Sign in with Apple on the channel
// `app.kinolune/apple_sign_in` (lib/account/apple_sheet.dart). `ask` takes
// the raw nonce of this sign-in, gives Apple its SHA-256 and answers with
// `{token: …}`, `{cancelled: true}` or `{}`: no window here, the browser
// does it. That is so in a build without the right to it: one signed by
// somebody else, and every Mac build outside the App Store.
import AuthenticationServices
import CryptoKit
import Foundation
import os

#if os(macOS)
  import AppKit
  import FlutterMacOS
#else
  import Flutter
  import UIKit
#endif

final class AppleSignInBridge: NSObject {
  static let shared = AppleSignInBridge()

  private static let log = Logger(subsystem: "app.kinolune", category: "apple-sign-in")

  private var channel: FlutterMethodChannel?
  private var asked: FlutterResult?
  /// Kept while its window is open: nobody else holds it.
  private var controller: ASAuthorizationController?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/apple_sign_in", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "ask" else { return result(FlutterMethodNotImplemented) }
      guard let self, let nonce = call.arguments as? String, !nonce.isEmpty else {
        return result(Self.unavailable)
      }
      self.ask(nonce, result)
    }
    self.channel = channel
  }

  static let unavailable: [String: Any] = [:]
  static let cancelled: [String: Any] = ["cancelled": true]

  /// What Apple puts into the token; the backend knows both forms.
  static func hashed(_ nonce: String) -> String {
    SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// An error is a wish of the person only when Apple says so.
  static func answer(to error: Error) -> [String: Any] {
    (error as? ASAuthorizationError)?.code == .canceled ? cancelled : unavailable
  }

  private func ask(_ nonce: String, _ result: @escaping FlutterResult) {
    guard Self.permitted else { return result(Self.unavailable) }
    // Asked again while a window was open: the first one is over.
    finish(Self.cancelled)
    asked = result
    let request = ASAuthorizationAppleIDProvider().createRequest()
    request.requestedScopes = [.email]
    request.nonce = Self.hashed(nonce)
    let controller = ASAuthorizationController(authorizationRequests: [request])
    controller.delegate = self
    controller.presentationContextProvider = self
    self.controller = controller
    controller.performRequests()
  }

  private func finish(_ answer: [String: Any]) {
    let result = asked
    asked = nil
    controller = nil
    result?(answer)
  }

  /// Whether this build was signed with the right to the window. An iPhone
  /// does not say; there the window answers with an error at once.
  private static var permitted: Bool {
    #if os(macOS)
      guard let task = SecTaskCreateFromSelf(nil) else { return false }
      let right = "com.apple.developer.applesignin" as CFString
      return SecTaskCopyValueForEntitlement(task, right, nil) != nil
    #else
      return true
    #endif
  }
}

extension AppleSignInBridge: ASAuthorizationControllerDelegate {
  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    guard controller === self.controller else { return }
    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
      let data = credential.identityToken, let token = String(data: data, encoding: .utf8)
    else { return finish(Self.unavailable) }
    finish(["token": token])
  }

  func authorizationController(
    controller: ASAuthorizationController, didCompleteWithError error: Error
  ) {
    guard controller === self.controller else { return }
    let e = error as NSError
    Self.log.info("no sign-in from the window: \(e.domain, privacy: .public) \(e.code)")
    finish(Self.answer(to: error))
  }
}

extension AppleSignInBridge: ASAuthorizationControllerPresentationContextProviding {
  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    #if os(macOS)
      return NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    #else
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      let front = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
      return front?.keyWindow ?? front?.windows.first ?? ASPresentationAnchor()
    #endif
  }
}
