// SPDX-License-Identifier: MPL-2.0
//
// SUB-033: device keys in memory for tests. The proofs are fake strings in
// the shape `FakeAccountServer.signer` checks (key, method, path, body
// length, bearer, counter); the real Ed25519 proofs are tested in Rust
// (pa-frb `cloud_device`, pa-plus-token).

import 'package:kinolune/account/device_keys.dart';

class FakeDeviceKeys implements DeviceKeys {
  /// Keys by account id.
  final keys = <String, String>{};
  int _made = 0;
  int _proofs = 0;

  /// Every call fails with this secret store code.
  String? failWith;

  final calls = <String>[];

  DeviceKeyInfo _info(String key, bool created) =>
      DeviceKeyInfo(publicKey: key, thumbprint: 'thumb-$key', created: created);

  void _check() {
    if (failWith case final code?) throw DeviceKeyException(code);
  }

  @override
  Future<DeviceKeyInfo> ensure(String accountId) async {
    _check();
    calls.add('ensure');
    final kept = keys[accountId];
    if (kept != null) return _info(kept, false);
    return _info(keys[accountId] = 'pub-${++_made}', true);
  }

  @override
  Future<DeviceKeyInfo> rotate(String accountId) async {
    _check();
    calls.add('rotate');
    return _info(keys[accountId] = 'pub-${++_made}', true);
  }

  @override
  Future<String> prove(
    String accountId, {
    required String method,
    required String path,
    required List<int> body,
    String? token,
  }) async {
    _check();
    final key = keys[accountId];
    if (key == null) throw const DeviceKeyException('no_key');
    return [
      'fake-kp1',
      key,
      method,
      path,
      '${body.length}',
      token ?? '-',
      '${++_proofs}',
    ].join('|');
  }

  @override
  Future<void> forget(String accountId) async {
    calls.add('forget');
    keys.remove(accountId);
  }
}
