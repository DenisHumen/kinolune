// SPDX-License-Identifier: MPL-2.0
//
// The user's own Kinolune server (SRV-006) as a source: the app asks the
// server who it is and which certificate it presents (the user trusts it
// once, by its fingerprint), signs in with a name and password, and the
// core keeps only a refresh token. The server's libraries are then scanned
// into the library like any other source and shown with the same screens.

import '../integration/kinolune.dart';
import 'core_source_manager.dart';
import 'source_manager.dart';

/// What the server said about itself before signing in.
class KinoluneServerInfo {
  const KinoluneServerInfo({
    required this.address,
    required this.version,
    this.fingerprint,
    this.setupRequired = false,
  });

  /// `https://host:port`, as the source stores it.
  final String address;

  /// Version of the server program.
  final String version;

  /// `sha256:…` of the server's certificate; null over plain HTTP.
  final String? fingerprint;

  /// It has no owner yet: nobody can sign in, it is to be set up.
  final bool setupRequired;
}

/// Signing in to the own server.
abstract class KinoluneLink {
  /// Asks the server at [address] who it is (nothing secret is sent).
  Future<KinoluneServerInfo> probe(String address);

  /// Signs in and adds the server as a source; the password is not kept.
  Future<ManagedSource> signIn({
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  });

  /// Signs source [id] in again (new password, address or certificate).
  Future<ManagedSource> signInAgain(
    String id, {
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  });
}

/// [KinoluneLink] on the core source manager.
class CoreKinoluneLink implements KinoluneLink {
  CoreKinoluneLink(this._core);

  final CoreSources _core;

  /// The core source manager (SRV-025: the united catalog of the servers).
  CoreSources get core => _core;

  static Future<CoreKinoluneLink> open({
    required String dbPath,
    required String dataDir,
  }) async => CoreKinoluneLink(
    await CoreSources.open(dbPath: dbPath, dataDir: dataDir),
  );

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on SourcesError catch (e) {
      throw SourceException.fromCore(e.code, e.message);
    }
  }

  @override
  Future<KinoluneServerInfo> probe(String address) => _guard(() async {
    final s = await _core.kinoluneProbe(address: address);
    return KinoluneServerInfo(
      address: s.address,
      version: s.version,
      fingerprint: s.fingerprint,
      setupRequired: s.setupRequired,
    );
  });

  @override
  Future<ManagedSource> signIn({
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  }) => _guard(
    () async => CoreSourceManager.sourceOf(
      await _core.kinoluneAdd(
        address: address,
        fingerprint: fingerprint,
        user: username,
        password: password,
        name: name,
      ),
    ),
  );

  @override
  Future<ManagedSource> signInAgain(
    String id, {
    required String address,
    String? fingerprint,
    required String username,
    required String password,
    String? name,
  }) => _guard(() async {
    final n = int.tryParse(id);
    if (n == null) {
      throw SourceException(SourceErrorCode.sourceMissing, 'source $id');
    }
    return CoreSourceManager.sourceOf(
      await _core.kinoluneUpdate(
        id: n,
        address: address,
        fingerprint: fingerprint,
        user: username,
        password: password,
        name: name,
      ),
    );
  });
}
