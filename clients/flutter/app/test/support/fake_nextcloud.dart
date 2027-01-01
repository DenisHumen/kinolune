// SPDX-License-Identifier: MPL-2.0
//
// A Nextcloud client for widget tests (NET-025): access is "granted in the
// browser" after a few polls; optionally the server has a self-signed
// certificate first, no browser sign-in, or is not a Nextcloud at all.

import 'package:kinolune/sources/nextcloud_link.dart';
import 'package:kinolune/sources/source_manager.dart';

/// A Nextcloud client that records the calls.
class FakeNextcloudLink implements NextcloudLink {
  FakeNextcloudLink({
    this.pollsUntilGranted = 1,
    this.selfSigned = false,
    this.browserOff = false,
    this.notNextcloud = false,
  });

  final calls = <String>[];
  int pollsUntilGranted;

  /// The first start fails on an untrusted certificate.
  bool selfSigned;

  /// The server has no Login Flow v2: an app password is needed.
  final bool browserOff;
  final bool notNextcloud;

  /// So many polls do not reach the server.
  int lostPolls = 0;

  /// The first [finish] fails.
  bool finishFails = false;
  int _polls = 0;
  int _handles = 0;

  static const fingerprintValue =
      'sha256:2f7a0c9be1d34c5a8f6e0b7d9c1a2e3f4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e';

  static const account = NextcloudAccount(
    userId: 'anna',
    displayName: 'Anna',
    server: 'https://cloud.example',
    version: '31.0.4',
    folders: [
      NextcloudFolder(path: '/Shared Movies', shared: true, detail: 'Bob'),
      NextcloudFolder(path: '/NAS', shared: false, detail: 'SMB/CIFS'),
    ],
  );

  @override
  Future<NextcloudTicket> start(
    String address, {
    required String appName,
    String? tlsPin,
  }) async {
    calls.add('start $address${tlsPin == null ? '' : ' pinned'}');
    if (notNextcloud) {
      throw const SourceException(
        SourceErrorCode.unsupported,
        'server: unsupported: https://x: not a Nextcloud server (no status.php)',
      );
    }
    if (browserOff) {
      throw const SourceException(
        SourceErrorCode.unsupported,
        'server: unsupported: https://x: browser sign-in is not available (HTTP 404)',
      );
    }
    if (selfSigned && tlsPin == null) {
      throw const SourceException(
        SourceErrorCode.other,
        'server: other: /status.php: untrusted TLS certificate (UnknownIssuer)',
      );
    }
    return NextcloudTicket(
      handle: BigInt.from(++_handles),
      loginUrl: 'https://cloud.example/login/v2/flow/abc',
      server: 'https://cloud.example',
      version: '31.0.4',
    );
  }

  @override
  Future<NextcloudAccount?> poll(BigInt handle) async {
    calls.add('poll');
    if (lostPolls > 0) {
      lostPolls--;
      throw const SourceException(SourceErrorCode.unreachable, 'no network');
    }
    return ++_polls >= pollsUntilGranted ? account : null;
  }

  @override
  Future<(BigInt, NextcloudAccount)> signInWithAppPassword(
    String address,
    String loginName,
    String appPassword, {
    String? tlsPin,
  }) async {
    calls.add('app password $loginName');
    return (BigInt.from(++_handles), account);
  }

  @override
  Future<String> fingerprint(String address) async {
    calls.add('fingerprint');
    return fingerprintValue;
  }

  @override
  Future<ManagedSource> finish(
    BigInt handle, {
    String? name,
    String? sourceId,
  }) async {
    calls.add(sourceId == null ? 'finish ${name ?? '-'}' : 'relink $sourceId');
    if (finishFails) {
      finishFails = false;
      throw const SourceException(SourceErrorCode.other, 'not saved');
    }
    return ManagedSource(
      id: sourceId ?? '88',
      type: SourceType.nextcloud,
      name: name ?? 'Nextcloud · Anna',
      address: 'https://cloud.example/remote.php/dav/files/anna/',
      username: 'anna',
      hasPassword: true,
    );
  }

  @override
  void cancel(BigInt handle) => calls.add('cancel');
}
