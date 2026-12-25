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
import '../widgets/k_overlays.dart';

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
    final seen = await showKDialog<bool>(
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
          icon: Icons.fingerprint,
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
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l.reviewHashNoticesTitle),
      content: SizedBox(
        width: 480,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final n in notices)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.reviewHashNoticeBody(
                        n.oldTitle ?? n.path.split('/').last,
                        n.newTitle,
                      ),
                      style: theme.textTheme.bodyMedium,
                    ),
                    Text(
                      n.path.split('/').last,
                      style: theme.textTheme.labelSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        KButton(
          key: const ValueKey('hash-notices-done'),
          label: l.reviewHashNoticesDone,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
  }
}
