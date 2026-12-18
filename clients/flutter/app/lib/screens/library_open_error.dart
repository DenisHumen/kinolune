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

import '../errors/error_view.dart';
import '../errors/friendly_errors.dart' show ErrorFix;
import '../integration/library.dart' show LibraryRepairMode, isLibraryInUse;
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/k_overlays.dart';
import '../widgets/calm_error.dart';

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
    final theme = Theme.of(context);
    final repairError = _repairError;
    final inUse = isLibraryInUse(widget.reason);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: FocusTraversalGroup(
                child: Column(
                  key: const ValueKey('library-open-error'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l.libraryOpenFailedTitle,
                      style: theme.textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    FriendlyErrorView(
                      text: inUse
                          ? l.libraryOpenInUseText
                          : l.libraryOpenFailedText,
                      fix: ErrorFix.retry,
                      fixKey: const ValueKey('library-open-retry'),
                      onFix: _busy ? null : _retry,
                      details: repairError == null
                          ? '${widget.reason}'
                          : '${widget.reason}\n\n$repairError',
                    ),
                    // A repair under another running app would fight it.
                    if (widget.onRepair != null && !_busy && !inUse) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: OutlinedButton.icon(
                          key: const ValueKey('library-open-repair'),
                          onPressed: _repair,
                          icon: const Icon(Icons.build_outlined),
                          label: Text(l.libraryRepair),
                        ),
                      ),
                    ],
                    if (repairError != null) ...[
                      const SizedBox(height: 12),
                      CalmErrorText(
                        l.libraryRepairFailed,
                        textKey: const ValueKey('library-repair-failed'),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                    if (_busy) ...[
                      const SizedBox(height: 16),
                      const LinearProgressIndicator(),
                    ],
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
    builder: (context) => AlertDialog(
      key: const ValueKey('library-repair-confirm'),
      title: Text(l.libraryRepairTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.libraryRepairText),
            if (rollback) ...[
              const SizedBox(height: 12),
              Text(l.libraryRepairRollbackText),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('library-repair-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.commonCancel),
        ),
        if (rollback)
          TextButton(
            key: const ValueKey('library-repair-rollback'),
            onPressed: () =>
                Navigator.of(context).pop(LibraryRepairMode.preMigrationCopy),
            child: Text(l.libraryRepairRollback),
          ),
        TextButton(
          key: const ValueKey('library-repair-ok'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(LibraryRepairMode.rebuild),
          child: Text(l.libraryRepair),
        ),
      ],
    ),
  );
}
