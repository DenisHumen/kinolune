// SPDX-License-Identifier: MPL-2.0
// TV-001: empty screen for a section that has no implementation yet.
// DSN-030 (v2): a glass plaque over the ambient background.
import SwiftUI

struct SectionPlaceholderView: View {
    let tab: AppTab

    var body: some View {
        VStack(spacing: 28) {
            tab.icon.image()
                .resizable()
                .frame(width: 110, height: 110)
                .foregroundStyle(V2.palette.accent2)
            Text(tab.title)
                .font(.system(size: 52, weight: .bold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier(tab.screenID)
            Text("Coming soon")
                .font(.body)
                .foregroundStyle(V2.palette.textMuted)
        }
        .padding(.horizontal, 120)
        .padding(.vertical, 70)
        .glass(.regular, cornerRadius: V2.panelRadius)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .v2Background()
    }
}

#Preview {
    SectionPlaceholderView(tab: .movies)
}
