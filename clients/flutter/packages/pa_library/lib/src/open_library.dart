// SPDX-License-Identifier: MPL-2.0

import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:pa_core/pa_core.dart'
    show
        CoreRepairMode,
        CoreV0Source,
        LibraryError,
        libraryHasPreMigrationCopy,
        repairLibraryFile;
import 'package:path/path.dart' as p;

import 'library.dart';
import 'rust_library.dart';

/// File name of the Rust-core (schema v1) database in the app data folder.
const coreDbFileName = 'kinolune-core.db';

/// File name of the `pa_library` v0 database in the app data folder.
const legacyV0DbFileName = 'kinolune.db';

/// The library the app runs on, and how it got there.
class OpenedLibrary {
  const OpenedLibrary._(
    this.library, {
    required this.onRustCore,
    this.importedV0 = false,
    this.v0SourceIds = const {},
    this.fallbackReason,
  });

  final Library library;

  /// True for [RustLibrary], false for the v0 Dart fallback.
  final bool onRustCore;

  /// A v0 database was imported in this start. Its music tags and the items
  /// of network shares are only read by a scan, so the app should run one.
  final bool importedV0;

  /// Core source id (as the app's source manager shows it) → id of the v0
  /// source it was imported from, for the import of this start: the app
  /// kept SMB passwords under the v0 id (LIB-015). Empty otherwise.
  final Map<String, String> v0SourceIds;

  /// Why the app runs on v0 although the Rust core was asked for (the native
  /// library is missing or the core failed to open or import); null if not.
  final Object? fallbackReason;
}

/// The core database is there but could not be opened (BUG-078): the app
/// shows «Не удалось открыть медиатеку» with [cause] instead of an empty
/// library. Never thrown when [coreDbFileName] does not exist yet.
class LibraryOpenFailure implements Exception {
  const LibraryOpenFailure(this.cause, {required this.attempts});

  /// What the last attempt failed with.
  final Object cause;

  /// How many times opening was tried.
  final int attempts;

  @override
  String toString() => 'LibraryOpenFailure after $attempts attempt(s): $cause'; // l10n-ignore
}

/// `true` if [error] (or the cause of a [LibraryOpenFailure]) says the
/// library is open in another Kinolune process (LIB-030): closing that one
/// is the fix, and a repair must not run under it.
bool isLibraryInUse(Object error) => switch (error) {
  LibraryOpenFailure(:final cause) => isLibraryInUse(cause),
  LibraryError(:final code) => code == 'in_use',
  _ => false,
};

/// Pauses between attempts to open the core database: another process (a
/// second app that is closing, an antivirus, a backup) may hold the file
/// for a moment (BUG-078).
const defaultOpenRetryDelays = [
  Duration(milliseconds: 500),
  Duration(seconds: 1),
  Duration(seconds: 2),
];

/// Opens the app library in [dataDir] (UI-024, ADR-0032).
///
/// With [rustCore] (the default) the library runs on the Rust core: the
/// database is [coreDbFileName]; a v0 database ([legacyV0DbFileName]) next
/// to it is imported on the first start and then renamed to
/// `kinolune.db.v0.bak` (with `-wal`/`-shm`; a free `.v0.bak.N` name if a
/// backup is already there). Nothing is deleted: the backup stays until the
/// user removes it.
///
/// The v0 Dart library ([SqliteLibrary]) is the fallback: when [rustCore] is
/// false, or — only before the first start on the core, while
/// [coreDbFileName] does not exist — when the native core cannot be loaded
/// ([initCore] throws) or the import fails. In that case the v0 database is
/// used as before — if it was already renamed, the newest backup is moved
/// back first.
///
/// BUG-078: once [coreDbFileName] exists the library lives there, and v0 is
/// never opened instead (it would show an empty library and «lose» every
/// source). Opening is tried again after each of [retryDelays]; if it still
/// fails, [LibraryOpenFailure] is thrown for the app's error screen.
///
/// [initCore], [externalLibrary] and [retryDelays] are for tests.
Future<OpenedLibrary> openAppLibrary(
  String dataDir, {
  bool rustCore = true,
  ExternalLibrary? externalLibrary,
  Future<void> Function()? initCore,
  List<Duration> retryDelays = defaultOpenRetryDelays,
}) async {
  final v0Path = p.join(dataDir, legacyV0DbFileName);
  if (!rustCore) {
    return OpenedLibrary._(await _openV0(v0Path), onRustCore: false);
  }

  final corePath = p.join(dataDir, coreDbFileName);
  final coreExists = File(corePath).existsSync();
  var attempts = 0;
  RustLibrary? lib;
  try {
    await (initCore?.call() ??
        RustLibrary.ensureInitialized(externalLibrary: externalLibrary));
    // Network sources are connected by the app once the secret store is
    // open (RustLibrary.connectSources, after openPlatformSecrets).
    for (var i = 0; ; i++) {
      attempts++;
      try {
        lib = await RustLibrary.open(corePath);
        break;
      } catch (_) {
        if (!coreExists || i >= retryDelays.length) rethrow;
        await Future<void>.delayed(retryDelays[i]);
      }
    }
    // META-021: MusicBrainz and Cover Art Archive after every scan.
    lib.musicMetadata = true;
    // UI-057: when the next episodes of ongoing shows air.
    lib.airingRefresh = true;
    // BUG-076: the daily check of the database for damage.
    lib.integrityChecks = true;
    final report = await lib.importLegacyV0(v0Path);
    return OpenedLibrary._(
      lib,
      onRustCore: true,
      importedV0: report != null,
      v0SourceIds: {
        for (final s in report?.v0Sources ?? const <CoreV0Source>[])
          '${s.sourceId}': s.v0Id,
      },
    );
  } catch (e) {
    try {
      await lib?.close();
    } catch (_) {
      // Already broken; the fallback below is what matters.
    }
    // BUG-078: the library lives in the core database; v0 would be empty.
    if (coreExists) {
      throw LibraryOpenFailure(e, attempts: attempts == 0 ? 1 : attempts);
    }
    // The v0 file is renamed only after a successful import, so it is still
    // in place here (or restored from the newest backup).
    return OpenedLibrary._(
      await _openV0(v0Path),
      onRustCore: false,
      fallbackReason: e,
    );
  }
}

/// How «Восстановить» on «Не удалось открыть медиатеку» repairs the core
/// database (BUG-078).
enum LibraryRepairMode {
  /// Rebuild it from what is readable; the old file is kept next to it.
  rebuild,

  /// Put back the copy made before the last update's migrations; changes
  /// made since then are lost, the current file is kept next to it.
  preMigrationCopy,
}

/// True when «Восстановить» can offer [LibraryRepairMode.preMigrationCopy]:
/// a readable copy of the core database from before the last migrations is
/// in [dataDir]. False when the native core cannot be loaded.
Future<bool> canRestorePreMigrationCopy(
  String dataDir, {
  ExternalLibrary? externalLibrary,
}) async {
  try {
    await RustLibrary.ensureInitialized(externalLibrary: externalLibrary);
    return await libraryHasPreMigrationCopy(
      path: p.join(dataDir, coreDbFileName),
    );
  } catch (_) {
    return false;
  }
}

/// «Восстановить» (BUG-078, BUG-076): repairs the core database in
/// [dataDir] while it is not open. Nothing is deleted; returns the path of
/// the old file kept next to the database. Open the library again
/// afterwards ([openAppLibrary]); its first scan recomputes what the
/// repair lost. Throws when the core cannot be loaded or there is nothing
/// to repair.
Future<String> repairAppLibrary(
  String dataDir,
  LibraryRepairMode mode, {
  ExternalLibrary? externalLibrary,
}) async {
  await RustLibrary.ensureInitialized(externalLibrary: externalLibrary);
  final summary = await repairLibraryFile(
    path: p.join(dataDir, coreDbFileName),
    mode: switch (mode) {
      LibraryRepairMode.rebuild => CoreRepairMode.rebuild,
      LibraryRepairMode.preMigrationCopy => CoreRepairMode.preMigrationCopy,
    },
  );
  return summary.keptPath;
}

Future<Library> _openV0(String v0Path) async {
  if (!File(v0Path).existsSync()) {
    final backup = newestLegacyV0Backup(v0Path);
    if (backup != null) {
      for (final suffix in ['', '-wal', '-shm']) {
        final f = File('$backup$suffix');
        if (f.existsSync()) f.renameSync('$v0Path$suffix');
      }
    }
  }
  return Library.open(v0Path);
}

/// A backup path for the v0 database at [v0Path] that is free for the
/// database and its `-wal`/`-shm` files: `<v0Path>.v0.bak`, else
/// `<v0Path>.v0.bak.1`, `.2`, …
String freeLegacyV0BackupPath(String v0Path) {
  bool free(String base) => !['', '-wal', '-shm'].any(
    (s) =>
        FileSystemEntity.typeSync('$base$s') != FileSystemEntityType.notFound,
  );
  final base = '$v0Path.v0.bak';
  if (free(base)) return base;
  for (var n = 1; ; n++) {
    if (free('$base.$n')) return '$base.$n';
  }
}

/// The most recently renamed v0 backup of [v0Path] (highest number), or
/// null.
String? newestLegacyV0Backup(String v0Path) {
  final base = '$v0Path.v0.bak';
  String? newest = File(base).existsSync() ? base : null;
  var best = 0;
  final dir = Directory(p.dirname(v0Path));
  if (!dir.existsSync()) return newest;
  final prefix = '${p.basename(base)}.';
  for (final e in dir.listSync(followLinks: false)) {
    final name = p.basename(e.path);
    if (e is! File || !name.startsWith(prefix)) continue;
    final n = int.tryParse(name.substring(prefix.length));
    if (n != null && n > best) {
      best = n;
      newest = e.path;
    }
  }
  return newest;
}
