// SPDX-License-Identifier: MPL-2.0
//
// BUG-078: the core database is there but could not be opened. Instead of
// an empty library (the old v0 fallback, which looked like «the source is
// gone»), the app shows what happened, keeps the data untouched and offers
// «Повторить» and «Восстановить» (BUG-076: the database is rebuilt from
// what is readable, or the copy from before the last update is put back;
// the old file is always kept). The cause is under «Подробнее» and in the
// diagnostics log.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaCrescent, PaGlassSettings, PaLightScope;

import '../errors/error_view.dart';
import '../errors/friendly_errors.dart'
    show ErrorFix, errorCodeOf, errorFixLabel;
import '../integration/library.dart' show LibraryRepairMode, isLibraryInUse;
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/k_overlays.dart';
import '../widgets/calm_error.dart';
import '../widgets/thing_row.dart';
import '../widgets/focusable.dart';
import '../widgets/k_window.dart';
import '../widgets/form_window.dart';

/// Repairs the library in the chosen way; throws when it could not.
typedef LibraryRepair = Future<void> Function(LibraryRepairMode mode);

/// The whole app while the library cannot be opened: one screen.
class LibraryOpenErrorApp extends StatelessWidget {
  const LibraryOpenErrorApp({
    super.key,
    required this.formFactor,
    required this.reason,
    required this.onRetry,
    this.onRepair,
    this.canRestorePreMigrationCopy = false,
  });

  final FormFactor formFactor;

  /// Why opening failed (technical; shown under «Подробнее»).
  final Object reason;

  /// Opens the library again; the app replaces this screen on success.
  final VoidCallback onRetry;

  /// «Восстановить»; null hides it. After a repair the screen calls
  /// [onRetry].
  final LibraryRepair? onRepair;

  /// The confirmation also offers the copy from before the last update.
  final bool canRestorePreMigrationCopy;

  @override
  Widget build(BuildContext context) => MaterialApp(
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    debugShowCheckedModeBanner: false,
    theme: buildKinoluneTheme(formFactor),
    darkTheme: buildKinoluneTheme(formFactor),
    themeMode: ThemeMode.dark,
    shortcuts: {
      ...WidgetsApp.defaultShortcuts,
      // D-pad centre / remote OK.
      const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
    },
    builder: (_, child) => FormFactorScope(
      formFactor: formFactor,
      // The glass of the palette, as in the app itself.
      child: PaGlassSettings(
        scheme: KColors.glass,
        child: PaLightScope(child: child!),
      ),
    ),
    home: LibraryOpenErrorScreen(
      reason: reason,
      onRetry: onRetry,
      onRepair: onRepair,
      canRestorePreMigrationCopy: canRestorePreMigrationCopy,
    ),
  );
}

/// «Не удалось открыть медиатеку» with «Повторить» and «Восстановить».
class LibraryOpenErrorScreen extends StatefulWidget {
  const LibraryOpenErrorScreen({
    super.key,
    required this.reason,
    required this.onRetry,
    this.onRepair,
    this.canRestorePreMigrationCopy = false,
  });

  final Object reason;
  final VoidCallback onRetry;
  final LibraryRepair? onRepair;
  final bool canRestorePreMigrationCopy;

  @override
  State<LibraryOpenErrorScreen> createState() => _LibraryOpenErrorScreenState();
}

class _LibraryOpenErrorScreenState extends State<LibraryOpenErrorScreen> {
  bool _busy = false;

  /// Why the last repair failed; shown under «Подробнее» too.
  Object? _repairError;

  void _retry() {
    setState(() => _busy = true);
    widget.onRetry();
  }

  Future<void> _repair() async {
    final repair = widget.onRepair;
    if (repair == null) return;
    final mode = await _confirmRepair(
      context,
      widget.canRestorePreMigrationCopy,
    );
    if (mode == null || !mounted) return;
    setState(() {
      _busy = true;
      _repairError = null;
    });
    try {
      await repair(mode);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _repairError = e;
      });
      return;
    }
    // Repaired: open it again; the app replaces this screen.
    widget.onRetry();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final repairError = _repairError;
    final inUse = isLibraryInUse(widget.reason);
    // BUG-399: the file is sound, there is no room to open it or another
    // program holds it. A repair would not help.
    final passing = switch (errorCodeOf(widget.reason)) {
      'no_space' => l.errorNoSpace, // l10n-ignore
      'busy' => l.errorBusy, // l10n-ignore
      _ => null,
    };
    final low = MediaQuery.sizeOf(context).height < 560;
    // Calm (DSN-054): nothing is lost, so nothing is red. The moon of the
    // first run, one sentence, one action; the repair is the second step.
    return Scaffold(
      backgroundColor: KColors.bgBase,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: FocusTraversalGroup(
                child: Column(
                  key: const ValueKey('library-open-error'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PaCrescent(size: low ? 104 : 168),
                    SizedBox(height: low ? 12 : 24),
                    Semantics(
                      header: true,
                      child: Text(
                        l.libraryOpenFailedTitle,
                        textAlign: TextAlign.center,
                        style: theme.headlineMedium,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      passing ??
                          (inUse
                              ? l.libraryOpenInUseText
                              : l.libraryOpenFailedText),
                      textAlign: TextAlign.center,
                      style: theme.bodyLarge?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                    if (repairError != null) ...[
                      const SizedBox(height: 14),
                      CalmErrorText(
                        l.libraryRepairFailed,
                        textKey: const ValueKey('library-repair-failed'),
                        style: theme.bodyMedium,
                      ),
                    ],
                    const SizedBox(height: 26),
                    KButton(
                      key: const ValueKey('library-open-retry'),
                      autofocus: d.isTv,
                      lens: true,
                      busy: _busy,
                      icon: Icons.refresh_rounded,
                      label: errorFixLabel(l, ErrorFix.retry),
                      onPressed: _busy ? null : _retry,
                    ),
                    // A repair under another running app would fight it.
                    if (widget.onRepair != null &&
                        !_busy &&
                        !inUse &&
                        passing == null) ...[
                      const SizedBox(height: 12),
                      KButton(
                        key: const ValueKey('library-open-repair'),
                        onPressed: _repair,
                        icon: Icons.build_outlined,
                        label: l.libraryRepair,
                      ),
                    ],
                    const SizedBox(height: 18),
                    ErrorDetails(
                      details: repairError == null
                          ? '${widget.reason}'
                          : '${widget.reason}\n\n$repairError',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// «Восстановить медиатеку?»: what the repair does and keeps; with
/// [rollback] also the copy from before the last update. Null: cancelled.
Future<LibraryRepairMode?> _confirmRepair(BuildContext context, bool rollback) {
  final l = context.l10n;
  return showKDialog<LibraryRepairMode>(
    context: context,
    builder: (context) => KWindow(
      key: const ValueKey('library-repair-confirm'),
      title: l.libraryRepairTitle,
      message: l.libraryRepairText,
      actions: [
        KButton(
          key: const ValueKey('library-repair-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          label: l.commonCancel,
        ),
        KButton(
          key: const ValueKey('library-repair-ok'),
          autofocus: true,
          primary: true,
          onPressed: () => Navigator.of(context).pop(LibraryRepairMode.rebuild),
          label: l.libraryRepair,
        ),
      ],
      child: rollback
          ? FormOutset(
              child: ThingRow(
                key: const ValueKey('library-repair-rollback'),
                title: l.libraryRepairRollback,
                detail: l.libraryRepairRollbackText,
                detailLines: 6,
                trailing: const RowChevron(),
                onTap: () =>
                    Navigator.of(context)
                        .pop(LibraryRepairMode.preMigrationCopy),
              ),
            )
          : null,
    ),
  );
}
