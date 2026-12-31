// SPDX-License-Identifier: MPL-2.0
// BUG-445: the caption style of the system (Settings → Accessibility →
// Subtitles & Captioning) for the player of the app.

import CoreText
import Flutter
import MediaAccessibility
import UIKit

/// Channel `app.kinolune/captioning`, method `captionStyle`: what
/// `SystemCaptionStyle` of pa_player reads, with the keys and values of its
/// Android side (PaPlayerPlugin.kt).
final class CaptionStyleBridge {
  static let shared = CaptionStyleBridge()

  private var channel: FlutterMethodChannel?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.kinolune/captioning", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      result(call.method == "captionStyle" ? Self.current() : FlutterMethodNotImplemented)
    }
    self.channel = channel
  }

  static func current() -> [String: Any] {
    let user = MACaptionAppearanceDomain.user
    var style: [String: Any] = [
      "enabled": MACaptionAppearanceGetDisplayType(user) == .alwaysOn,
      // The system always has a style, and its own players use it for every
      // subtitle, not only while captions are on.
      "applies": true,
      "fontScale": Double(MACaptionAppearanceGetRelativeCharacterSize(user, nil)),
    ]
    style["foregroundColor"] = argb(
      MACaptionAppearanceCopyForegroundColor(user, nil).takeRetainedValue(),
      MACaptionAppearanceGetForegroundOpacity(user, nil))
    style["backgroundColor"] = argb(
      MACaptionAppearanceCopyBackgroundColor(user, nil).takeRetainedValue(),
      MACaptionAppearanceGetBackgroundOpacity(user, nil))
    style["windowColor"] = argb(
      MACaptionAppearanceCopyWindowColor(user, nil).takeRetainedValue(),
      MACaptionAppearanceGetWindowOpacity(user, nil))
    style["edgeType"] = edge(MACaptionAppearanceGetTextEdgeStyle(user, nil))
    style["typeface"] = typeface(
      MACaptionAppearanceCopyFontDescriptorForStyle(user, nil, .default).takeRetainedValue())
    let languages = MACaptionAppearanceCopySelectedLanguages(user).takeRetainedValue() as? [String]
    style["locale"] = languages?.first
    return style
  }

  static func argb(_ color: CGColor, _ opacity: CGFloat) -> Int? {
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
      let c = color.converted(to: srgb, intent: .defaultIntent, options: nil)?.components,
      c.count >= 3
    else { return nil }
    func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    let alpha = opacity * (c.count > 3 ? c[3] : 1)
    return byte(alpha) << 24 | byte(c[0]) << 16 | byte(c[1]) << 8 | byte(c[2])
  }

  /// Android's `CaptionStyle.EDGE_TYPE_*`.
  static func edge(_ style: MACaptionAppearanceTextEdgeStyle) -> Int? {
    switch style {
    case .none: return 0
    case .uniform: return 1
    case .dropShadow: return 2
    case .raised: return 3
    case .depressed: return 4
    default: return nil
    }
  }

  /// Android's name for a font of this kind.
  static func typeface(_ font: CTFontDescriptor) -> String {
    let traits = CTFontDescriptorCopyAttribute(font, kCTFontTraitsAttribute) as? [CFString: Any]
    let bits = (traits?[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0
    if bits & CTFontSymbolicTraits.traitMonoSpace.rawValue != 0 { return "monospace" }
    if bits & CTFontSymbolicTraits.traitCondensed.rawValue != 0 { return "sans-serif-condensed" }
    switch (bits & CTFontSymbolicTraits.traitClassMask.rawValue) >> 28 {
    case 1, 2, 3, 4, 5, 7: return "serif"
    case 10: return "cursive"
    default: break
    }
    let family = CTFontDescriptorCopyAttribute(font, kCTFontFamilyNameAttribute) as? String ?? ""
    switch family {
    case "Copperplate": return "sans-serif-smallcaps"
    case "Snell Roundhand", "Zapfino": return "cursive"
    case "Chalkboard SE", "Marker Felt", "Noteworthy": return "casual"
    default: return "sans-serif"
    }
  }
}
