// SPDX-License-Identifier: MPL-2.0
//
// UI-076: opening the library is the one thing the first screen waits for.

import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' as core;

import '../build_info.dart';
import '../config.dart';
import '../flavor.dart';
import '../integration/library.dart';
import '../platform/form_factor.dart';
import '../screens/library_open_error.dart';
import 'start_screen.dart';
import 'start_trace.dart';

/// Opens the library; while the core database is there but cannot be
/// opened ([LibraryOpenFailure], BUG-078), shows «Не удалось открыть
/// медиатеку» and tries again on «Повторить».
Future<OpenedLibrary> openLibraryOrAsk(
  String dir,
  FormFactor formFactor,
) async {
  for (var attempt = 1; ; attempt++) {
    try {
      // A slow opening (a migration, a repair) shows the mark of
      // StartScreen.arm in main (DSN-058).
      return await StartTrace.instance.step(
        'library.open',
        () => openAppLibrary(dir, rustCore: AppConfig.rustCore),
      );
    } on LibraryOpenFailure catch (e) {
      // Goes to the diagnostics log (CORE-008) with the cause.
      debugPrint('Library not opened: $e');
      final retry = Completer<void>();
      final rollback =
          AppConfig.rustCore && await canRestorePreMigrationCopy(dir);
      StartScreen.dismiss();
      runApp(
        LibraryOpenErrorApp(
          // A new screen each time: «Повторить» is pressable again.
          key: ValueKey(attempt),
          formFactor: formFactor,
          reason: e.cause,
          onRetry: retry.complete,
          // BUG-078 «Восстановить»: the self-healing of BUG-076 on demand.
          onRepair: AppConfig.rustCore
              ? (mode) async {
                  try {
                    final kept = await repairAppLibrary(dir, mode);
                    // The file name only: no user folders in the log.
                    final name = kept.split(RegExp(r'[/\\]')).last;
                    debugPrint(
                      'Library repaired (${mode.name}); old file kept: $name',
                    );
                  } catch (err) {
                    debugPrint('Library repair (${mode.name}) failed: $err');
                    rethrow;
                  }
                }
              : null,
          canRestorePreMigrationCopy: rollback,
        ),
      );
      await retry.future;
    }
  }
}

/// LIB-030 (1): the database's log goes into its file when the app quits
/// (desktop asks first) or leaves the screen (a phone or a TV box may end a
/// background app without a word), so an ended process leaves a whole file.
/// The listener lives as long as the app.
void checkpointOnLeave(RustLibrary library) {
  AppLifecycleListener(
    onHide: () => unawaited(library.checkpoint()),
    onExitRequested: () async {
      await library.checkpoint();
      return AppExitResponse.exit;
    },
  );
}

/// CORE-013: the Dart and Rust halves must be the same flavor. A mismatch
/// is a packaging error: fatal in debug builds, logged in release builds.
void checkBuildFlavor() {
  final problem = checkCoreFlavor(core.buildFlavor());
  if (problem == null) return;
  debugPrint('Build flavor mismatch: $problem');
  assert(false, 'Build flavor mismatch: $problem'); // l10n-ignore
}

/// About (UI-016): the core's own version, flavor and capabilities.
BuildInfo coreBuildInfo() {
  try {
    return BuildInfo(
      coreVersion: core.coreVersion(),
      coreFlavor: core.buildFlavor(),
      coreCapabilities: core.buildCapabilities(),
    );
  } catch (e) {
    debugPrint('Core build info not read: $e');
    return const BuildInfo();
  }
}
