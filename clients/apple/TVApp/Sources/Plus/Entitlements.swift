// SPDX-License-Identifier: MPL-2.0
// TV-011 (ADR-0229, ADR-0136 §2): the one place the tvOS app asks whether a
// Kinolune+ feature may be used. The Swift side of `Entitlements` in
// pa-runtime (src/entitlements.rs) and of `PlusEntitlements` in the Flutter
// app: the same stable feature names. ``LocalFree`` is the answer without a
// Kinolune+ account; with one, ``AccountModel`` answers from the account
// (`AccountEntitlements`, SYNC-023). Nothing here talks to a backend.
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
    /// SUB-039: the remote of devices that are not at home.
    case remoteControl = "remote_control"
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
    /// The app's Kinolune+ entitlements (``LocalFree`` without an account).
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

    /// What a TV gets from Kinolune+ (ADR-0136 §2): the own server away from
    /// home (this app opens it there since SUB-053) and the cloud copy of
    /// progress and profiles.
    static let rows: [Row] = [
        Row(feature: .remoteRelay, title: String(localized: "Access Away from Home")),
        Row(feature: .cloudSync, title: String(localized: "Cloud Sync")),
    ]

    /// The rows this account has; the rest would only say what it lacks.
    static func shown(in entitlements: any Entitlements) -> [Row] {
        rows.filter { entitlements.allows($0.feature) }
    }

    /// The value shown next to a row. `blocked`: why our relay does not work
    /// now (``HomeAway/blocked``).
    static func state(
        of feature: PlusFeature, in entitlements: any Entitlements, blocked: String? = nil
    ) -> String {
        guard entitlements.allows(feature) else { return String(localized: "Needs Kinolune+") }
        guard feature == .remoteRelay else { return String(localized: "Included") }
        switch blocked {
        case "relay_not_ready": return String(localized: "Coming soon")
        case "relay_limit_reached", "relay_full": return String(localized: "Limit reached")
        default: return String(localized: "Included")
        }
    }
}
