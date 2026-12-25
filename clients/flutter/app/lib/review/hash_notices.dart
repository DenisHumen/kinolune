// SPDX-License-Identifier: MPL-2.0

/// META-011: the user is told when a file's AniDB hash overrode its name.
///
/// Recognition applies the hash on its own (a correct match is never asked
/// about, BUG-009); this quiet home line only says that it happened and
/// what changed. «Понятно» marks the notices as seen.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' show CoreMatchNotice;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../start/first_frame.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';

/// One line on the home screen while there are unseen hash notices.
class HashNoticesBanner extends StatefulWidget {
  const HashNoticesBanner({super.key});

  @override
  State<HashNoticesBanner> createState() => _HashNoticesBannerState();
}

class _HashNoticesBannerState extends State<HashNoticesBanner>
    with FirstFramePart {
  RustLibrary? _library;
  List<CoreMatchNotice> _notices = const [];
  StreamSubscription<void>? _sub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lib = Services.of(context).library;
    final rust = lib is RustLibrary ? lib : null;
    if (!identical(rust, _library)) {
      _sub?.cancel();
      _library = rust;
      _sub = rust?.dataChanges.listen((_) => _load());
      _load();
    }
    if (rust == null) partRead();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    List<CoreMatchNotice> notices;
    try {
      notices = await _library?.matchNotices() ?? const [];
    } catch (_) {
      notices = const [];
    }
    partRead();
    if (mounted) setState(() => _notices = notices);
  }

  Future<void> _open() async {
    final lib = _library;
    final notices = _notices;
    if (lib == null || notices.isEmpty) return;
    final seen = await showKForm<bool>(
      context: context,
      builder: (context) => HashNoticesDialog(notices: notices),
    );
    if (seen != true) return;
    await lib.markMatchNoticesSeen([for (final n in notices) n.id.toInt()]);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final notices = _notices;
    if (notices.isEmpty) return const SizedBox.shrink();
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(d.pageInsets.left, 8, d.pageInsets.right, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: KButton(
          key: const ValueKey('home-hash-notices'),
          label: context.l10n.reviewHashNoticesLine(notices.length),
          icon: Icons.fingerprint_rounded,
          onPressed: _open,
        ),
      ),
    );
  }
}

/// The corrected files: what the name said and what the hash says.
/// Pops `true` on «Понятно».
class HashNoticesDialog extends StatelessWidget {
  const HashNoticesDialog({super.key, required this.notices});

  final List<CoreMatchNotice> notices;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    return FormWindow(
      title: l.reviewHashNoticesTitle,
      padded: false,
      // The one answer: it was read. «Back» leaves the line for later.
      main: FormAction(
        key: const ValueKey('hash-notices-done'),
        icon: Icons.check_rounded,
        autofocus: d.isTv,
        label: l.reviewHashNoticesDone,
        onPressed: () => Navigator.of(context).pop(true),
      ),
      children: [
        for (final n in notices)
          _Corrected(
            text: l.reviewHashNoticeBody(
              n.oldTitle ?? n.path.split('/').last,
              n.newTitle,
            ),
            file: n.path.split('/').last,
          ),
      ],
    );
  }
}

/// One corrected file: what was and what is, and the file under it. The
/// remote stops at it, so that a long list can be read to its end.
class _Corrected extends StatelessWidget {
  const _Corrected({required this.text, required this.file});

  final String text;
  final String file;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    Widget words(bool active) => Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: KColors.overlay(active ? .09 : 0),
        borderRadius: BorderRadius.circular(d.controlRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 2),
          Text(
            file,
            style: rowDetailStyle(context),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
    if (!d.isTv) return words(false);
    return KFocusable(
      light: false,
      focusScale: 1,
      radius: d.controlRadius,
      semanticLabel: '$text. $file',
      builder: (context, active) => words(active),
    );
  }
}
