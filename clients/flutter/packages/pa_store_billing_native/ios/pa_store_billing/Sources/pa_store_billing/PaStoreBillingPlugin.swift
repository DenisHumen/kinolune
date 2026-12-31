// SPDX-License-Identifier: MPL-2.0
// SUB-049: what Flutter's own StoreKit plugin does not have, on the channel
// `app.kinolune/store_billing` (lib/src/store_kit.dart). `manage` opens the
// sheet of Apple where a subscription is changed or cancelled, over the app,
// at the one of the product id it takes, and answers when it is closed: true,
// or false when it did not open.
// `willRenew` takes a product id and answers whether Apple will renew that
// subscription; nil when it does not say.
import Flutter
import StoreKit
import UIKit

public final class PaStoreBillingPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/store_billing", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(PaStoreBillingPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "manage":
      let product = call.arguments as? String
      Task { @MainActor in result(await Self.manage(product)) }
    case "willRenew":
      guard let product = call.arguments as? String else { return result(nil) }
      Task { @MainActor in result(await Self.willRenew(product)) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @MainActor
  private static func manage(_ product: String?) async -> Bool {
    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    guard let scene else { return false }
    do {
      // Ours at once; the list of all of them where iOS cannot do that.
      if #available(iOS 17.0, *), let product,
        let group = await transaction(product)?.subscriptionGroupID
      {
        try await AppStore.showManageSubscriptions(in: scene, subscriptionGroupID: group)
      } else {
        try await AppStore.showManageSubscriptions(in: scene)
      }
      return true
    } catch {
      return false
    }
  }

  private static func transaction(_ product: String) async -> Transaction? {
    guard case .verified(let transaction)? = await Transaction.latest(for: product) else {
      return nil
    }
    return transaction
  }

  private static func willRenew(_ product: String) async -> Bool? {
    guard let group = await transaction(product)?.subscriptionGroupID,
      let statuses = try? await Product.SubscriptionInfo.status(for: group)
    else { return nil }
    for status in statuses
    where status.state == .subscribed || status.state == .inGracePeriod
      || status.state == .inBillingRetryPeriod
    {
      if case .verified(let info) = status.renewalInfo { return info.willAutoRenew }
    }
    return nil
  }
}
