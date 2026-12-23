// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../l10n/l10n.dart';
import '../services/secret_storage.dart';
import '../services/secure_store.dart';

/// "is locked", "did not respond"… — the end of "because the system
/// keychain …".
String secretFallbackWhy(AppLocalizations l, SecretFallbackKind? kind) =>
    switch (kind) {
      SecretFallbackKind.unavailable => l.secretsWhyUnavailable,
      SecretFallbackKind.locked => l.secretsWhyLocked,
      SecretFallbackKind.timeout => l.secretsWhyTimeout,
      SecretFallbackKind.failed || null => l.secretsWhyFailed,
    };

/// Product name of a secure backend of the core (not translated).
String secretBackendName(String backend) => switch (backend) {
  'secret-service' => 'Secret Service', // l10n-ignore
  'keychain' => 'Keychain', // l10n-ignore
  'credential-manager' => 'Windows Credential Manager', // l10n-ignore
  // The phone's own store, reached through the app: Android or iOS.
  'platform' when defaultTargetPlatform == TargetPlatform.iOS =>
    'Keychain', // l10n-ignore
  'platform' => 'Android Keystore', // l10n-ignore
  _ => backend,
};

/// BUG-259: runs [save]. When the keychain does not take a secret, says so
/// and answers false.
Future<bool> saveSecret(
  BuildContext context,
  Future<void> Function() save,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final text = context.l10n.secretsNotSaved;
  try {
    await save();
    return true;
  } on SecureStoreException {
    messenger?.showSnackBar(SnackBar(content: Text(text)));
    return false;
  }
}

/// Settings → Privacy: where secrets are.
String secretStorageText(AppLocalizations l, SecretStorageInfo info) =>
    info.isFallback
    ? l.settingsPrivacySecretsFile(
        secretFallbackWhy(l, info.fallbackKind),
        info.fallbackFile ?? '',
      )
    : l.settingsPrivacySecretsKeychain(secretBackendName(info.backend));

/// The one-time notice of the encrypted-file fallback.
String secretFallbackNotice(AppLocalizations l, SecretStorageInfo info) =>
    l.secretsNoticeFallback(kAppName, secretFallbackWhy(l, info.fallbackKind));
