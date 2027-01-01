// SPDX-License-Identifier: MPL-2.0
// BUG-734: the addresses of the project that the TV shows, in one place. The
// same pages as `privacyPolicyUrl` of the Flutter app (branding.dart).
import Foundation

enum KinoluneSite {
    static let base = "https://kinolune.com"
    static let repository = "https://github.com/DenisHumen/kinolune"

    /// The privacy policy in the language of the app; English for the rest.
    static func privacyPolicy(language: String? = Bundle.main.preferredLocalizations.first) -> String {
        let code = language.map { String($0.prefix(2)) } ?? "en"
        return "\(base)/\(["en", "uk", "ru"].contains(code) ? code : "en")/privacy/"
    }

    /// An address as people read it: «kinolune.com/en/privacy».
    static func readable(_ address: String) -> String {
        var text = address.replacingOccurrences(of: "https://", with: "")
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
