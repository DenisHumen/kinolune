// SPDX-License-Identifier: MPL-2.0
// TV-011 (ADR-0229, ADR-0136 §2): the one place the tvOS app asks whether a
// Kinolune+ feature may be used. The Swift side of `Entitlements` in
// pa-runtime (src/entitlements.rs) and of `PlusEntitlements` in the Flutter
// app: the same stable feature names, and `LocalFree` as the only source
// until accounts and the subscription reach the TV (SUB-010). Nothing here
// talks to a backend; a later source (the core's EntitlementService over
// UniFFI, fed by the signed token of pa-plus-token) replaces `LocalFree`
// without changing the callers.
//
// Free-forever features (the local library, playback, profiles, parental
// control, App Lock, the status screen) never ask this.
import Foundation
import SwiftUI

/// A feature that needs our backend (ADR-0136 §2): the same names as
/// `Feature::ALL` in pa-runtime and `kPlusFeatures` in the Flutter app.
enum PlusFeature: String, CaseIterable, Sendable {
    case remoteRelay = "remote_relay"
    case cloudSync = "cloud_sync"
    case push
    case providerQuota = "provider_quota"
    case ai
    case betaChannel = "beta_channel"
    case cosmetics
}

/// What this installation may use now.
protocol Entitlements: Sendable {
    func allows(_ feature: PlusFeature) -> Bool
}

/// No account, no subscription: no feature that needs our backend. The
/// default everywhere.
struct LocalFree: Entitlements {
    func allows(_: PlusFeature) -> Bool { false }
}

/// A fixed grant, for tests and previews only.
struct GrantedEntitlements: Entitlements {
    var features: Set<PlusFeature>
    func allows(_ feature: PlusFeature) -> Bool { features.contains(feature) }
}

private struct EntitlementsKey: EnvironmentKey {
    static let defaultValue: any Entitlements = LocalFree()
}

extension EnvironmentValues {
    /// The app's Kinolune+ entitlements (``LocalFree`` until accounts exist).
    var entitlements: any Entitlements {
        get { self[EntitlementsKey.self] }
        set { self[EntitlementsKey.self] = newValue }
    }
}

/// Settings rows of the TV that belong to Kinolune+. Each reads its state
/// through ``Entitlements``; none of them calls a backend.
enum PlusSettings {
    struct Row: Identifiable, Equatable {
        var feature: PlusFeature
        var title: String
        var id: String { feature.rawValue }
    }

    /// What a TV may get from Kinolune+ (ADR-0136 §2): watching away from
    /// home and the cloud copy of progress and profiles.
    static let rows: [Row] = [
        Row(feature: .remoteRelay, title: String(localized: "Access Away from Home")),
        Row(feature: .cloudSync, title: String(localized: "Cloud Sync")),
    ]

    /// The value shown next to a row.
    static func state(of feature: PlusFeature, in entitlements: any Entitlements) -> String {
        entitlements.allows(feature) ? String(localized: "Included") : String(localized: "Needs Kinolune+")
    }
}
