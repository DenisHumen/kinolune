// SPDX-License-Identifier: MPL-2.0
//
// BUG-078: the core database is there but could not be opened. Instead of
// an empty library (the old v0 fallback, which looked like «the source is
// gone»), the app shows what happened, keeps the data untouched and offers
// «Повторить»; the cause is under «Подробнее» and in the diagnostics log.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../errors/error_view.dart';
import '../errors/friendly_errors.dart' show ErrorFix;
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../theme/kinolune_theme.dart';

/// The whole app while the library cannot be opened: one screen.
class LibraryOpenErrorApp extends StatelessWidget {
  const LibraryOpenErrorApp({
    super.key,
    required this.formFactor,
    required this.reason,
    required this.onRetry,
  });

  final FormFactor formFactor;

  /// Why opening failed (technical; shown under «Подробнее»).
  final Object reason;

  /// Opens the library again; the app replaces this screen on success.
  final VoidCallback onRetry;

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
    home: LibraryOpenErrorScreen(reason: reason, onRetry: onRetry),
  );
}

/// «Не удалось открыть медиатеку» with «Повторить».
class LibraryOpenErrorScreen extends StatefulWidget {
  const LibraryOpenErrorScreen({
    super.key,
    required this.reason,
    required this.onRetry,
  });

  final Object reason;
  final VoidCallback onRetry;

  @override
  State<LibraryOpenErrorScreen> createState() => _LibraryOpenErrorScreenState();
}

class _LibraryOpenErrorScreenState extends State<LibraryOpenErrorScreen> {
  bool _busy = false;

  void _retry() {
    setState(() => _busy = true);
    widget.onRetry();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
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
                      text: l.libraryOpenFailedText,
                      fix: ErrorFix.retry,
                      fixKey: const ValueKey('library-open-retry'),
                      onFix: _busy ? null : _retry,
                      details: '${widget.reason}',
                    ),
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
