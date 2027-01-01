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
// `language` is the one chosen in the app. BUG-499: `draw` gives a picture of
// that button, `width` by `height` points at `scale`: a window over the page
// blurs what Flutter draws and not a view of the system.
//
// SUB-050: `web` opens the page `url` in the sign-in window of the system
// and answers with `{link: …}`, the address of `scheme` it went to at the
// end, `{cancelled: true}` or `{}`: the window did not open.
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
  private var web: ASWebAuthenticationSession?
  private var webAsked: FlutterResult?
  /// Counts the windows: a late answer of an old one is not taken.
  private var webs = 0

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
      if call.method == "draw" {
        let png = AppleSignInButtonFactory.drawn(call.arguments)
        return result(png.map(FlutterStandardTypedData.init(bytes:)))
      }
      if call.method == "language" {
        if Self.speak(call.arguments as? String, .standard) {
          // Flutter asks for the languages again: «that of the system» in the
          // settings of the app is right at once.
          NotificationCenter.default.post(
            name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        }
        return result(nil)
      }
      if call.method == "web" {
        guard let self, let asked = call.arguments as? [String: String],
          let url = asked["url"].flatMap(URL.init(string:)), let scheme = asked["scheme"]
        else { return result(Self.unavailable) }
        return self.open(url, scheme, result)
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
      guard
        defaults.string(forKey: ours) != language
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

  /// What the window of the system said at its end.
  static func answer(link: URL?, error: Error?) -> [String: Any] {
    if let link { return ["link": link.absoluteString] }
    let closed = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
    return closed ? cancelled : unavailable
  }

  /// With the cookies of the browser: who is signed in to Google there only
  /// picks the account.
  private func open(_ url: URL, _ scheme: String, _ result: @escaping FlutterResult) {
    // Asked again while a window was open: the first one is over.
    web?.cancel()
    finishWeb(Self.cancelled)
    webAsked = result
    let number = webs + 1
    webs = number
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) {
      [weak self] link, error in
      let answer = Self.answer(link: link, error: error)
      DispatchQueue.main.async {
        guard let self, self.webs == number else { return }
        self.finishWeb(answer)
      }
    }
    session.presentationContextProvider = self
    web = session
    if !session.start() { finishWeb(Self.unavailable) }
  }

  private func finishWeb(_ answer: [String: Any]) {
    let result = webAsked
    webAsked = nil
    web = nil
    result?(answer)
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

extension AppleSignInBridge: ASAuthorizationControllerPresentationContextProviding,
  ASWebAuthenticationPresentationContextProviding
{
  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    Self.front
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    Self.front
  }

  private static var front: ASPresentationAnchor {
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

  /// The same button as a PNG; nil without a size.
  static func drawn(_ arguments: Any?) -> Data? {
    let asked = arguments as? [String: Any]
    func number(_ key: String) -> CGFloat {
      CGFloat((asked?[key] as? NSNumber)?.doubleValue ?? 0)
    }
    let size = CGSize(width: number("width"), height: number("height"))
    let scale = number("scale")
    guard size.width > 0, size.height > 0, scale > 0,
      size.width * scale < 8192, size.height * scale < 8192
    else { return nil }
    let button = button(arguments)
    button.frame = CGRect(origin: .zero, size: size)
    #if os(macOS)
      button.layoutSubtreeIfNeeded()
      guard
        let picture = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()),
          pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8, samplesPerPixel: 4,
          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
          bitsPerPixel: 0)
      else { return nil }
      picture.size = size
      button.cacheDisplay(in: button.bounds, to: picture)
      return picture.representation(using: .png, properties: [:])
    #else
      button.layoutIfNeeded()
      let format = UIGraphicsImageRendererFormat()
      format.scale = scale
      return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
        button.layer.render(in: context.cgContext)
      }
    #endif
  }

  #if os(macOS)
    func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
      // The button of the page speaks for it (BUG-714).
      let button = Self.button(args)
      button.setAccessibilityElement(false)
      return button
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
