// SPDX-License-Identifier: MPL-2.0
//
// SITE-004: the update check reads the signed `releases.json` of the
// channel (verified in the core, `pa_update::manifest::verify_manifest`;
// its Rust tests cover the signature). Here: what the app does with a
// verified manifest, a missing one (GitHub API fallback) and a refused one
// (no update, never the fallback), and that the channel of the controller
// picks the manifest.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/updates/app_version.dart';
import 'package:kinolune/features/updates/installers.dart';
import 'package:kinolune/features/updates/releases.dart';
import 'package:kinolune/features/updates/update_controller.dart';
import 'package:kinolune/features/updates/update_platform.dart';
import 'package:kinolune/services/preferences.dart';

import 'support/fake_release_host.dart';

const apk = 'kinolune-0.1.0-alpha.7-android-x86_64.apk';
final good = utf8.encode('the new apk');

void main() {
  late FakeReleaseHost host;
  late Directory cache;
  late FakeRelease alpha7;
  final logs = <String>[];

  setUp(() async {
    host = await FakeReleaseHost.start();
    cache = Directory.systemTemp.createTempSync('site004-cache');
    logs.clear();
    alpha7 = FakeRelease(
      '0.1.0-alpha.7',
      notes: 'Faster scans\n\n## Downloads\n| x |',
      assets: {
        apk: good,
        'SHA256SUMS': utf8.encode('sums'),
        'SHA256SUMS.minisig': utf8.encode('sig'),
      },
    );
    host.releases.add(alpha7);
  });

  tearDown(() async {
    await host.close();
    if (cache.existsSync()) cache.deleteSync(recursive: true);
  });

  SignedManifestSource source(
    ManifestFetch fetch, {
    UpdateChannel Function()? channel,
  }) {
    final github = GitHubReleaseSource(api: host.api);
    return SignedManifestSource(
      fetch: fetch,
      channel: channel ?? () => UpdateChannel.beta,
      fallback: github,
      notes: github.release,
      log: (level, message) => logs.add('$level $message'),
    );
  }

  test(
    'a verified manifest names the release, changelog from GitHub',
    () async {
      final s = source((_) async => host.manifest(alpha7));
      final [r] = await s.releases();
      expect(r.tag, 'app-v0.1.0-alpha.7');
      expect(r.version.text, '0.1.0-alpha.7');
      expect(r.prerelease, isTrue);
      expect(r.changelog, 'Faster scans');
      // The checksum files sit next to the assets of the manifest.
      expect(r.asset(apk)?.size, good.length);
      expect(
        r.asset('SHA256SUMS')?.url.path,
        '/download/app-v0.1.0-alpha.7/SHA256SUMS',
      );
      expect(
        r.asset('SHA256SUMS.minisig')?.url.path,
        '/download/app-v0.1.0-alpha.7/SHA256SUMS.minisig',
      );
      expect(host.seenUris.map((u) => u.path), [
        '/releases/tags/app-v0.1.0-alpha.7',
      ], reason: 'the release list comes from the manifest, not the API');
      // The changelog is fetched once per release.
      await s.releases();
      expect(host.requests, 1);
    },
  );

  test('no changelog when GitHub does not answer, the update stays', () async {
    host.failWith = 403;
    final [r] = await source((_) async => host.manifest(alpha7)).releases();
    expect(r.version.text, '0.1.0-alpha.7');
    expect(r.notes, isEmpty);
    expect(r.publishedAt, DateTime.utc(2026, 12, 3, 12));
  });

  test('not published yet: the GitHub API names releases', () async {
    final s = source(
      (_) async => throw const ManifestUnavailable(
        ManifestProblem.notPublished,
        'not_published',
        'HTTP 404',
      ),
    );
    final releases = await s.releases();
    expect(releases.map((r) => r.tag), ['app-v0.1.0-alpha.7']);
    expect(host.seenUris.single.path, '/releases');
    expect(logs.single, startsWith('info '));
  });

  test('refused manifest: no update, no fallback, a warning', () async {
    for (final code in ['bad_signature', 'signature_missing', 'invalid']) {
      logs.clear();
      final s = source(
        (_) async =>
            throw ManifestUnavailable(ManifestProblem.refused, code, 'x'),
      );
      expect(await s.releases(), isEmpty);
      expect(logs.single, contains(code));
    }
    expect(host.requests, 0, reason: 'never the unsigned API instead');
  });

  test('offline is a network error', () async {
    final s = source(
      (_) async => throw const ManifestUnavailable(
        ManifestProblem.offline,
        'offline',
        'dns',
      ),
    );
    await expectLater(s.releases(), throwsA(isA<UpdateNetworkException>()));
  });

  test('a manifest whose tag does not match its version is ignored', () async {
    final m = host.manifest(alpha7);
    final s = source(
      (_) async => VerifiedManifest(
        version: '0.1.0-alpha.8',
        tag: m.tag,
        prerelease: true,
        page: m.page,
        assets: m.assets,
      ),
    );
    expect(await s.releases(), isEmpty);
  });

  test('the controller asks for the manifest of its channel and installs '
      'from it', () async {
    final asked = <UpdateChannel>[];
    final verified = <String>[];
    late final UpdateController c;
    final installer = _Installer();
    c = UpdateController(
      current: AppVersion.tryParse('0.1.0-alpha.6')!,
      target: const UpdateTarget(UpdateKind.androidApk, abis: ['x86_64']),
      source: source((ch) async {
        asked.add(ch);
        return host.manifest(alpha7);
      }, channel: () => c.channel),
      verify:
          ({
            required File file,
            required String assetName,
            required List<int> sums,
            required String? signature,
          }) async {
            verified.add('$assetName ${utf8.decode(sums)} $signature');
          },
      cacheDir: Directory('${cache.path}/updates'),
      preferences: MemoryPreferences(),
      installer: installer,
    );
    await c.start();
    await c.check();
    // A pre-release build follows the beta channel.
    expect(asked, [UpdateChannel.beta]);
    expect(c.phase, UpdatePhase.available);
    await c.update();
    expect(verified, ['$apk sums sig']);
    expect(installer.installed, hasLength(1));
  });
}

class _Installer extends UpdateInstaller {
  final installed = <File>[];

  @override
  Future<InstallOutcome> install(File verified) async {
    installed.add(verified);
    return InstallOutcome.installed;
  }
}
