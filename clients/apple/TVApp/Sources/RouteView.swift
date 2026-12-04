// SPDX-License-Identifier: MPL-2.0
// TV-006: destination of an AppRoute. Until TV-007 brings the Detail
// screen this is a focusable placeholder that names the route.
import SwiftUI

struct RouteView: View {
    let route: AppRoute

    var body: some View {
        VStack(spacing: 28) {
            PaIcon.info.image()
                .resizable()
                .frame(width: 120, height: 120)
                .foregroundStyle(Theme.Color.textTertiary)
            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Theme.Color.textPrimary)
                .accessibilityIdentifier("route-screen")
            Button("Coming soon") {}
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Color.bgBase.ignoresSafeArea())
    }

    private var title: String {
        switch route {
        case let .item(id): "Item \(id)"
        case let .season(showID, number): "Season \(number) of \(showID)"
        }
    }
}
