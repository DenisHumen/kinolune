// SPDX-License-Identifier: MPL-2.0
// BUG-734: Settings → About → Privacy Policy. tvOS has no browser: a code for
// the phone and the address to type.
import SwiftUI

struct PrivacyPolicyView: View {
    @EnvironmentObject private var router: AppRouter
    private let address = KinoluneSite.privacyPolicy()
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        HStack(spacing: 90) {
            QRCode(text: address)
                .frame(width: 420, height: 420)
                .accessibilityIdentifier("privacy-qr")
            VStack(alignment: .leading, spacing: 26) {
                Text("Privacy Policy")
                    .font(.system(size: 52, weight: .bold))
                    .foregroundStyle(p.text)
                    .accessibilityIdentifier("screen-privacy")
                Text("Scan the code with your phone to read it.")
                    .font(.system(size: 30))
                    .foregroundStyle(p.textMuted)
                Text(verbatim: KinoluneSite.readable(address))
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(p.accent2)
                    .accessibilityIdentifier("privacy-address")
                // The page needs a place for the focus.
                Button("Done") { router.pop(in: .settings) }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .padding(.top, 16)
                    .accessibilityIdentifier("privacy-done")
            }
            .frame(width: 820, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .v2Background()
    }
}
