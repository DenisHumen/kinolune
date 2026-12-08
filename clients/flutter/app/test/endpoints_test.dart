// SPDX-License-Identifier: MPL-2.0
//
// SUB-034 (ADR-0226, ADR-0228): our addresses live in lib/endpoints.dart,
// what the app fetches today stays on GitHub Pages, and a build without
// Kinolune+ never opens a connection to our backend.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/branding.dart';
import 'package:kinolune/config.dart';
import 'package:kinolune/endpoints.dart';
import 'package:kinolune/plus/plus_token.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/twitch/twitch_embed.dart';

/// Fails every connection and remembers that one was attempted.
class _NoNetwork extends HttpOverrides {
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    throw StateError('the free path must not open a connection');
  }
}

void main() {
  test('built-in Kinolune+ addresses are HTTPS on kinolune.com', () {
    expect(KinoluneEndpoints.isOurs(Uri.parse(KinoluneEndpoints.api)), isTrue);
    for (final r in KinoluneEndpoints.relayDefaults) {
      expect(KinoluneEndpoints.isOurs(Uri.parse(r)), isTrue, reason: r);
    }
    for (final p in [
      KinoluneEndpoints.plannedSite,
      KinoluneEndpoints.plannedDocs,
      KinoluneEndpoints.plannedDownload,
    ]) {
      expect(KinoluneEndpoints.isOurs(Uri.parse(p)), isTrue, reason: p);
    }
  });

  test('isOurs refuses look-alikes', () {
    for (final bad in [
      'http://api.kinolune.com',
      'https://kinolune.com.evil.example',
      'https://evilkinolune.com',
      'https://user@api.kinolune.com',
      'https://api.kinolune.com:8443',
      'https://.kinolune.com',
      'https://a..kinolune.com',
      'https://api.kinolune.co',
      'https://a_b.kinolune.com',
      'kinolune.com',
    ]) {
      expect(KinoluneEndpoints.isOurs(Uri.parse(bad)), isFalse, reason: bad);
    }
    // The same good vectors as `is_ours_rejects_look_alikes` in pa-endpoints.
    for (final good in [
      'https://kinolune.com',
      'https://API.Kinolune.com/v1',
      'https://relay-eu.kinolune.com',
      'https://kinolune.com./x',
    ]) {
      expect(KinoluneEndpoints.isOurs(Uri.parse(good)), isTrue, reason: good);
    }
  });

  // The DNS of kinolune.com has no records yet (2026-12-08). Flip together
  // with the constants (docs/dev/endpoints.md).
  test('what the app opens today stays on GitHub Pages', () {
    expect(kPlusCheckoutSite, KinoluneEndpoints.pages);
    expect(kPlusCheckoutSite, isNot(contains(KinoluneEndpoints.domain)));
    expect(twitchEmbedParent, KinoluneEndpoints.pagesHost);
    expect(
      twitchEmbedBaseUrl().toString(),
      'https://denishumen.github.io/kinolune/twitch-embed',
    );
  });

  test('without Kinolune+ nothing talks to our backend', () async {
    expect(
      AppConfig.accountBackendUrl,
      isEmpty,
      reason: 'test builds have no KINOLUNE_ACCOUNT_URL',
    );
    final net = _NoNetwork();
    await HttpOverrides.runZoned(() async {
      // Even a session left over from an earlier build is not refreshed.
      final store = MemorySecureStore();
      await store.write(
        AccountController.sessionKey,
        '{"token":"t","account":{"id":"a"}}',
      );
      final account = AccountController.fromConfig(store);
      expect(account.phase, AccountPhase.unavailable);
      await account.restore();
      await account.refresh();
      expect(
        await account.signIn(AccountProvider.google, (_) async => true),
        isFalse,
      );
      expect(account.phase, AccountPhase.unavailable);
      expect(plusTokenExchange(), isNull);
    }, createHttpClient: net.createHttpClient);
    expect(net.clients, 0);
  });
}
