// SPDX-License-Identifier: MPL-2.0
//
// LIB-014: «Сохранить в файлах» on the «Исправить распознавание» page.
// «Записать NFO» puts what the library knows (title, plot, provider ids)
// next to the files in the Kodi/Jellyfin format; «Добавить ID в имя
// папки» appends ` [tmdbid-…]` to the work's own folder. Both are the
// user's command, both show where they write first; an existing NFO is
// replaced only after a question, and the old one goes to the source's
// trash. Read-only sources are left out by the core (ADR-0122).

import 'package:material_ui/material_ui.dart';

import '../errors/friendly_errors.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_overlays.dart';
import '../widgets/calm_error.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/k_window.dart';

/// The section; nothing for music or unknown items.
class KnowledgeSection extends StatefulWidget {
  const KnowledgeSection({
    super.key,
    required this.inbox,
    required this.itemId,
  });

  final ReviewInbox inbox;

  /// The work's item id (`m<work>`, `s<work>`).
  final String itemId;

  @override
  State<KnowledgeSection> createState() => _KnowledgeSectionState();
}

class _KnowledgeSectionState extends State<KnowledgeSection> {
  KnowledgePlan? _plan;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    KnowledgePlan? p;
    try {
      p = await widget.inbox.knowledgePlan(widget.itemId);
    } catch (_) {
      p = null;
    }
    if (mounted) setState(() => _plan = p);
  }

  Future<void> _run(Future<String> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l = context.l10n;
    try {
      final done = await action();
      messenger?.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      if (mounted) {
        setState(() => _error = l.reviewFolderFailed(errorTextOf(l, e)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted) await _load();
  }

  Future<bool> _confirmReplace() async {
    final l = context.l10n;
    return await showKDialog<bool>(
          context: context,
          builder: (c) => KWindow(
            key: const ValueKey('knowledge-replace-dialog'),
            title: l.reviewNfoReplaceTitle,
            message: l.reviewNfoReplaceBody,
            actions: [
              KButton(
                key: const ValueKey('knowledge-replace-cancel'),
                autofocus: KDensity.of(c).isTv,
                onPressed: () => Navigator.pop(c, false),
                label: l.commonCancel,
              ),
              KButton(
                key: const ValueKey('knowledge-replace-ok'),
                primary: true,
                onPressed: () => Navigator.pop(c, true),
                label: l.reviewNfoReplace,
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _export() async {
    final p = _plan;
    if (p == null) return;
    final replace = p.existingNfo.isNotEmpty;
    if (replace && !await _confirmReplace()) return;
    if (!mounted) return;
    final l = context.l10n;
    await _run(() async {
      final r = await widget.inbox.exportNfo(widget.itemId, replace: replace);
      return r.written > 0 ? l.reviewNfoDone : l.reviewNfoNothing;
    });
  }

  Future<void> _rename() async {
    final l = context.l10n;
    await _run(() async {
      final n = await widget.inbox.renameWithIds(widget.itemId);
      return n > 0 ? l.reviewIdRenameDone : l.reviewIdRenameNothing;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = _plan;
    if (p == null) return const SizedBox.shrink();
    final l = context.l10n;
    final quiet = rowDetailStyle(context);
    Widget words(String text, Key key) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(text, key: key, style: quiet),
    );
    Widget row({
      required Key key,
      required IconData icon,
      required String title,
      required List<String> what,
      required VoidCallback onTap,
    }) => FormOutset(
      child: ThingRow(
        key: key,
        picture: ThingPicture(icon: icon),
        title: title,
        detail: what.join('\n'),
        detailLines: 6,
        enabled: !_busy,
        onTap: onTap,
      ),
    );
    return FocusTraversalGroup(
      child: FormMore(
        key: const ValueKey('knowledge'),
        rowKey: const ValueKey('knowledge-open'),
        title: l.reviewKnowledgeSection,
        detail: l.reviewKnowledgeShort,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(l.reviewKnowledgeHint, style: quiet),
          ),
          if (p.ids.isEmpty)
            words(l.reviewKnowledgeNoIds, const ValueKey('knowledge-no-ids'))
          else ...[
            if (p.nfoPaths.isNotEmpty)
              row(
                key: const ValueKey('knowledge-nfo'),
                icon: Icons.description_outlined,
                title: l.reviewNfoExport,
                what: [
                  for (final path in p.nfoPaths)
                    p.existingNfo.contains(path)
                        ? l.reviewNfoExists(path)
                        : path,
                ],
                onTap: _export,
              ),
            if (p.renames.isNotEmpty)
              row(
                key: const ValueKey('knowledge-rename'),
                icon: Icons.drive_file_rename_outline_rounded,
                title: l.reviewIdRename,
                what: [
                  for (final (_, name) in p.renames) l.reviewIdRenameHint(name),
                ],
                onTap: _rename,
              ),
            if (p.nfoPaths.isEmpty && p.renames.isEmpty && !p.readOnly)
              words(
                l.reviewKnowledgeNowhere,
                const ValueKey('knowledge-nowhere'),
              ),
          ],
          if (p.readOnly)
            words(
              l.reviewKnowledgeReadOnly,
              const ValueKey('knowledge-read-only'),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: CalmErrorText(
                _error!,
                textKey: const ValueKey('knowledge-error'),
                style: quiet,
              ),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
