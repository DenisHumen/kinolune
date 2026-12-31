// SPDX-License-Identifier: MPL-2.0
//
// The error block of UI-044: one sentence, one «Исправить» button and the
// technical part (code, the core's message) folded under «Подробнее».
// [runErrorFix] does what the button promises.

import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../diagnostics/status_screen.dart' show openStatusScreen;
import '../l10n/l10n.dart';
import '../profiles/profile_flows.dart';
import '../screens/about_screen.dart';
import '../screens/add_source_dialog.dart' show showEditSourceDialog;
import '../screens/devices_screen.dart';
import '../screens/downloads_screen.dart';
import '../screens/sources_screen.dart';
import '../services/app_services.dart';
import '../shell/app_shell.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'friendly_errors.dart';
import '../widgets/calm_error.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';

/// Does what the «Исправить» button of [fix] promises. [source] is the
/// source the error is about (its form opens for [ErrorFix.editSource]);
/// [retry] repeats the failed step.
Future<void> runErrorFix(
  BuildContext context,
  ErrorFix fix, {
  ManagedSource? source,
  Future<void> Function()? retry,
}) async {
  Future<void> push(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  // BUG-337: a restricted profile fixes a source with the parent PIN.
  if ((fix == ErrorFix.editSource || fix == ErrorFix.openSources) &&
      (!await ensureSourcesAllowed(context) || !context.mounted)) {
    return;
  }
  switch (fix) {
    case ErrorFix.retry:
      await retry?.call();
    case ErrorFix.editSource:
      if (source != null) {
        await showEditSourceDialog(context, source);
      } else {
        await push(const SourcesScreen());
      }
    case ErrorFix.openSources:
      await push(const SourcesScreen());
    case ErrorFix.freeSpace:
      if (Services.read(context).offline != null) {
        await push(const DownloadsScreen());
      } else {
        _openSettings(context);
      }
    case ErrorFix.openSettings:
      _openSettings(context);
    case ErrorFix.openSync:
      await push(const DevicesScreen());
    case ErrorFix.openUpdates:
      await push(const AboutScreen());
    case ErrorFix.report:
      await openStatusScreen(context);
  }
}

void _openSettings(BuildContext context) {
  final shell = context.findAncestorStateOfType<AppShellState>();
  if (shell == null) return;
  shell.select(Section.settings);
  shell.navigatorOf(Section.settings)?.popUntil((r) => r.isFirst);
}

/// An error in plain words with its one action.
class FriendlyErrorView extends StatelessWidget {
  const FriendlyErrorView({
    super.key,
    required this.text,
    required this.fix,
    this.onFix,
    this.details,
    this.fixKey,
    this.fixLabel,
    this.fixIcon,
    this.compact = false,
  });

  /// Instead of the common words of [fix].
  final String? fixLabel;

  /// The icon of [fixLabel]; a folder without it.
  final IconData? fixIcon;

  /// The error of the core by its code: the common text and action.
  factory FriendlyErrorView.code(
    BuildContext context, {
    Key? key,
    required String code,
    String? message,
    VoidCallback? onFix,
    Key? fixKey,
  }) => FriendlyErrorView(
    key: key,
    text: errorText(context.l10n, code),
    fix: errorFixFor(code),
    onFix: onFix,
    fixKey: fixKey,
    details: message == null || message.isEmpty ? code : '$code: $message',
  );

  /// The sentence: what happened and what to do.
  final String text;
  final ErrorFix fix;

  /// Null hides the button (the place has its own action already).
  final VoidCallback? onFix;

  /// The code and the technical message: only under «Подробнее».
  final String? details;
  final Key? fixKey;

  /// Small text (inside a card).
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    // DSN-030: the full variant is calm — a small red mark, the words in
    // the text colour and one accent button; the compact one inside
    // cards stays a line of red text.
    final style = theme.textTheme.bodyLarge?.copyWith(
      color: KColors.textPrimary,
    );
    final d = details;
    final view = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (compact)
          CalmErrorText(text, style: theme.textTheme.bodySmall)
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: KColors.statusProblem.withValues(alpha: .14),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.priority_high_rounded,
                    size: 20,
                    color: KColors.statusProblem,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(text, style: style),
                ),
              ),
            ],
          ),
        if (onFix != null)
          Padding(
            padding: EdgeInsets.only(top: compact ? 8 : 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Tooltip(
                message: fixLabel ?? errorFixHint(l, fix),
                child: KButton(
                  key: fixKey,
                  label: fixLabel ?? errorFixLabel(l, fix),
                  icon: fixLabel != null
                      ? fixIcon ?? Icons.folder_open_rounded
                      : fix == ErrorFix.retry
                      ? Icons.refresh_rounded
                      : Icons.build_outlined,
                  // Inside a list the page has its own main action (DSN-054).
                  primary: !compact,
                  onPressed: onFix,
                ),
              ),
            ),
          ),
        if (d != null && d.isNotEmpty) ErrorDetails(details: d),
      ],
    );
    // UI-062: a full error screen is felt once; small errors inside cards
    // (several sources at once) are not.
    // UI-065: the gentle error sound on TV, once, with the haptic.
    return compact
        ? view
        : HapticOnShow(
            event: HapticEvent.error,
            child: UiSoundOnShow(sound: UiSound.error, child: view),
          );
  }
}

/// «Подробнее»: the code and the technical message, folded.
class ErrorDetails extends StatelessWidget {
  const ErrorDetails({super.key, required this.details});

  final String details;

  @override
  Widget build(BuildContext context) => FormMore(
    rowKey: const ValueKey('error-details'),
    title: context.l10n.sourcesErrorDetails,
    children: [
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: SelectableText(details, style: rowDetailStyle(context)),
      ),
    ],
  );
}
