// SPDX-License-Identifier: MPL-2.0
//
// SUB-033 (ADR-0217 §4, ADR-0222): the device key of a cloud account. Each
// device signed in to a Kinolune+ account has its own Ed25519 key; the
// backend binds service tokens to it and every paid request carries a
// `Kinolune-Proof` header signed by it, so a copied token alone is useless.
//
// The key lives in the core's secret store (`pa-secrets`: Android Keystore,
// Keychain, the OS keychain on desktops) and its private half never leaves
// Rust: the app only gets the public key and the proof of each request.

import 'package:pa_core/pa_core.dart' as core;

/// The public side of this device's key.
class DeviceKeyInfo {
  const DeviceKeyInfo({
    required this.publicKey,
    required this.thumbprint,
    this.created = false,
  });

  /// Ed25519 public key, base64url without padding.
  final String publicKey;

  /// Its `cnf` thumbprint (base64url SHA-256).
  final String thumbprint;

  /// The key was made just now: it still has to be registered.
  final bool created;
}

/// Why a device key call failed: `no_key`, `invalid_account`, `malformed`,
/// or a secret store code (`unavailable`, `locked`, `timeout`, `failed`).
class DeviceKeyException implements Exception {
  const DeviceKeyException(this.code);

  final String code;

  @override
  String toString() => 'DeviceKeyException($code)';
}

/// The device keys of the cloud accounts on this device.
abstract interface class DeviceKeys {
  /// The key of [accountId], made and stored on first use.
  Future<DeviceKeyInfo> ensure(String accountId);

  /// A new key for [accountId] (the backend will not take the old one).
  Future<DeviceKeyInfo> rotate(String accountId);

  /// The `Kinolune-Proof` header of one request: [method], [path] with the
  /// query exactly as sent, the raw [body] and the bearer [token] it
  /// carries.
  Future<String> prove(
    String accountId, {
    required String method,
    required String path,
    required List<int> body,
    String? token,
  });

  /// Deletes the key of [accountId] (the account was deleted).
  Future<void> forget(String accountId);
}

/// [DeviceKeys] in the Rust core (pa-frb `cloud_device_*`).
class CoreDeviceKeys implements DeviceKeys {
  const CoreDeviceKeys();

  static DeviceKeyInfo _info(core.CloudDeviceKeyInfo i) => DeviceKeyInfo(
    publicKey: i.publicKey,
    thumbprint: i.thumbprint,
    created: i.created,
  );

  static Future<T> _call<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on core.CloudDeviceError catch (e) {
      throw DeviceKeyException(e.code);
    }
  }

  @override
  Future<DeviceKeyInfo> ensure(String accountId) => _call(
    () async => _info(await core.cloudDeviceKeyEnsure(accountId: accountId)),
  );

  @override
  Future<DeviceKeyInfo> rotate(String accountId) => _call(
    () async => _info(await core.cloudDeviceKeyRotate(accountId: accountId)),
  );

  @override
  Future<String> prove(
    String accountId, {
    required String method,
    required String path,
    required List<int> body,
    String? token,
  }) => _call(
    () => core.cloudDeviceProve(
      accountId: accountId,
      method: method,
      path: path,
      body: body,
      token: token,
    ),
  );

  @override
  Future<void> forget(String accountId) =>
      _call(() => core.cloudDeviceKeyForget(accountId: accountId));
}
