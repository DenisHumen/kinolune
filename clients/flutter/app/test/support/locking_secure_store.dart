// SPDX-License-Identifier: MPL-2.0

import 'package:kinolune/services/secure_store.dart';

/// The keychain of an iPhone: while [locked] it neither gives nor takes, and
/// what it holds stays (BUG-259).
class LockingSecureStore extends MemorySecureStore {
  bool locked = false;

  /// [SecureStoreException.code] of a refusal.
  String code = 'locked';

  /// Calls it refused.
  int refused = 0;

  void _check() {
    if (!locked) return;
    refused++;
    throw SecureStoreException(code);
  }

  @override
  Future<String?> read(String key) async {
    _check();
    return super.read(key);
  }

  @override
  Future<void> write(String key, String? value) async {
    _check();
    await super.write(key, value);
  }
}
