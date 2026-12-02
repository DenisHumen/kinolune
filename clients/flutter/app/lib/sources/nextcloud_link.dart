// SPDX-License-Identifier: MPL-2.0
//
// Nextcloud (NET-025, ADR-NNNN) for the app: the user types only the
// server address; the server's own login page opens in the browser (with
// two-factor, SSO, anything it has), the user grants access there, and the
// app gets an app password — the user's password never passes through the
// app, and the access is revoked in the server's security settings. The
// source is a WebDAV source underneath; the core adds quick rescans (by
// ETag) and uploads in pieces that resume.

import '../integration/nextcloud.dart';
import 'core_source_manager.dart';
import 'source_manager.dart';

/// A browser sign-in waiting for the user.
class NextcloudTicket {
  const NextcloudTicket({
    required this.handle,
    required this.loginUrl,
    required this.server,
    this.product = 'Nextcloud', // l10n-ignore
    this.version = '',
  });

  final BigInt handle;

  /// The page to open in the browser.
  final String loginUrl;

  /// Where the server lives (`https://cloud.example`).
  final String server;
  final String product;
  final String version;
}

/// A folder beyond the user's own files.
class NextcloudFolder {
  const NextcloudFolder({
    required this.path,
    required this.shared,
    this.detail = '',
  });

  /// Path in the source (`/Movies`).
  final String path;

  /// Shared with the user (else an external storage).
  final bool shared;

  /// Who shared it, or the storage type.
  final String detail;
}

/// Who signed in.
class NextcloudAccount {
  const NextcloudAccount({
    required this.userId,
    required this.displayName,
    required this.server,
    this.product = 'Nextcloud', // l10n-ignore
    this.version = '',
    this.folders = const [],
  });

  final String userId;
  final String displayName;
  final String server;
  final String product;
  final String version;

  /// Shared with the user and external storages.
  final List<NextcloudFolder> folders;
}

/// The Nextcloud side of the app.
abstract class NextcloudLink {
  /// Finds the server at [address] (what the user typed) and starts the
  /// browser sign-in. [appName] names the access in the user's security
  /// settings. [tlsPin]: a self-signed certificate the user accepted.
  Future<NextcloudTicket> start(
    String address, {
    required String appName,
    String? tlsPin,
  });

  /// Null until access is granted in the browser.
  Future<NextcloudAccount?> poll(BigInt handle);

  /// Signs in with an app password made by hand (ownCloud, or the browser
  /// sign-in turned off); then [finish] with the handle.
  Future<(BigInt, NextcloudAccount)> signInWithAppPassword(
    String address,
    String loginName,
    String appPassword, {
    String? tlsPin,
  });

  /// The server certificate (`sha256:…`) to show for a self-signed server.
  Future<String> fingerprint(String address);

  /// Adds the source, or with [sourceId] signs that source in again.
  Future<ManagedSource> finish(BigInt handle, {String? name, String? sourceId});

  void cancel(BigInt handle);
}

/// [NextcloudLink] on the Rust core (`CoreNextcloud`).
class CoreNextcloudLink implements NextcloudLink {
  CoreNextcloudLink(this._core);

  final CoreNextcloud _core;

  static Future<CoreNextcloudLink> open({
    required CoreLibrary library,
    required String dataDir,
  }) async => CoreNextcloudLink(
    await CoreNextcloud.open(library_: library, dataDir: dataDir),
  );

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on SourcesError catch (e) {
      throw SourceException.fromCore(e.code, e.message);
    }
  }

  static NextcloudAccount _account(CoreNextcloudAccount a) => NextcloudAccount(
    userId: a.userId,
    displayName: a.displayName,
    server: a.server,
    product: a.product,
    version: a.version,
    folders: [
      for (final f in a.folders)
        NextcloudFolder(
          path: f.path,
          shared: f.kind == 'shared',
          detail: f.detail,
        ),
    ],
  );

  @override
  Future<NextcloudTicket> start(
    String address, {
    required String appName,
    String? tlsPin,
  }) => _guard(() async {
    final s = await _core.start(
      address: address,
      appName: appName,
      tlsPin: tlsPin,
    );
    return NextcloudTicket(
      handle: s.handle,
      loginUrl: s.loginUrl,
      server: s.server,
      product: s.product,
      version: s.version,
    );
  });

  @override
  Future<NextcloudAccount?> poll(BigInt handle) => _guard(() async {
    final a = await _core.poll(handle: handle);
    return a == null ? null : _account(a);
  });

  @override
  Future<(BigInt, NextcloudAccount)> signInWithAppPassword(
    String address,
    String loginName,
    String appPassword, {
    String? tlsPin,
  }) => _guard(() async {
    final s = await _core.signInWithAppPassword(
      address: address,
      loginName: loginName,
      appPassword: appPassword,
      tlsPin: tlsPin,
    );
    return (s.handle, _account(s.account));
  });

  @override
  Future<String> fingerprint(String address) =>
      _guard(() => _core.fingerprint(address: address));

  @override
  Future<ManagedSource> finish(
    BigInt handle, {
    String? name,
    String? sourceId,
  }) => _guard(() async {
    final s = await _core.finish(
      handle: handle,
      name: name,
      sourceId: sourceId == null ? null : int.parse(sourceId),
    );
    return CoreSourceManager.sourceOf(s);
  });

  @override
  void cancel(BigInt handle) => _core.cancel(handle: handle);
}
