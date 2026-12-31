// SPDX-License-Identifier: MPL-2.0
// SUB-046: the system window of Sign in with Apple on the channel
// `app.kinolune/apple_sign_in` (lib/account/apple_sheet.dart). `ask` takes
// the raw nonce of this sign-in, gives Apple its SHA-256 and answers with
// `{token: …}`, `{cancelled: true}` or `{}`: no window here, the browser
// does it. That is so in a build without the right to it: one signed by
// somebody else, and every Mac build outside the App Store.
//
// BUG-447: `button` says that Apple's own button can stand on the page
// (AppleSignInButtonFactory): the system draws the logo and the words;
// `language` is the one chosen in the app.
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

  func attach(_ registrar: FlutterPluginRegistrar) {
    #if os(macOS)
      let messenger = registrar.messenger
    #else
      let messenger = registrar.messenger()
    #endif
    registrar.register(AppleSignInButtonFactory(), withId: AppleSignInButtonFactory.id)
    let channel = FlutterMethodChannel(
      name: "app.kinolune/apple_sign_in", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "button" { return result(true) }
      if call.method == "language" {
        if Self.speak(call.arguments as? String, .standard) {
          // Flutter asks for the languages again: «that of the system» in the
          // settings of the app is right at once.
          NotificationCenter.default.post(
            name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        }
        return result(nil)
      }
      guard call.method == "ask" else { return result(FlutterMethodNotImplemented) }
      guard let self, let nonce = call.arguments as? String, !nonce.isEmpty else {
        return result(Self.unavailable)
      }
      self.ask(nonce, result)
    }
    self.channel = channel
  }

  /// The language chosen in the app, for what the system writes in it (the
  /// button above all), from the next start on. Without one the choice made
  /// in the Settings of the system stays: only our own is taken back. True:
  /// something changed.
  @discardableResult
  static func speak(_ language: String?, _ defaults: UserDefaults) -> Bool {
    let system = "AppleLanguages"
    let ours = "KinoluneLanguage"
    if let language {
      guard defaults.string(forKey: ours) != language
        || defaults.stringArray(forKey: system)?.first != language
      else { return false }
      defaults.set([language], forKey: system)
      defaults.set(language, forKey: ours)
    } else if defaults.string(forKey: ours) != nil {
      defaults.removeObject(forKey: system)
      defaults.removeObject(forKey: ours)
    } else {
      return false
    }
    return true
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

/// Apple's button, white, as round as the page asks. It only shows itself:
/// the press, the focus and the words for VoiceOver are the page's.
final class AppleSignInButtonFactory: NSObject, FlutterPlatformViewFactory {
  static let id = "app.kinolune/apple_sign_in_button"

  static func radius(_ arguments: Any?) -> CGFloat {
    let asked = (arguments as? [String: Any])?["radius"] as? NSNumber
    return CGFloat(asked?.doubleValue ?? 0)
  }

  static func button(_ arguments: Any?) -> ASAuthorizationAppleIDButton {
    let button = ASAuthorizationAppleIDButton(
      authorizationButtonType: .signIn, authorizationButtonStyle: .white)
    button.cornerRadius = radius(arguments)
    return button
  }

  #if os(macOS)
    func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
      Self.button(args)
    }

    func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
      FlutterStandardMessageCodec.sharedInstance()
    }
  #else
    func create(
      withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
    ) -> FlutterPlatformView {
      AppleSignInButtonView(Self.button(args))
    }

    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
      FlutterStandardMessageCodec.sharedInstance()
    }
  #endif
}

#if !os(macOS)
  private final class AppleSignInButtonView: NSObject, FlutterPlatformView {
    private let button: UIView

    init(_ button: UIView) {
      self.button = button
      button.isUserInteractionEnabled = false
      button.isAccessibilityElement = false
      button.accessibilityElementsHidden = true
    }

    func view() -> UIView { button }
  }
#endif
