// SPDX-License-Identifier: MPL-2.0
//
// «Корзина» in «Настройки → Сервер → <сервер>» (SRV-030): what was deleted
// at the server to its trash. «Восстановить» puts a film back with its
// subtitles, «Удалить навсегда» asks first. Not there while the trash is
// empty and for a server that does not delete yet.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/calm_error.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/thing_row.dart';
import 'server_setup_screen.dart' show serverErrorText;

class ServerTrashSection extends StatefulWidget {
  const ServerTrashSection({
    super.key,
    required this.session,
    this.revision = 0,
    this.onRestored,
  });

  final ServerSession session;

  /// Bumped by the screen when the server says something changed.
  final int revision;

  /// A film is back at the server: the library here looks for it.
  final VoidCallback? onRestored;

  @override
  State<ServerTrashSection> createState() => _ServerTrashSectionState();
}

class _ServerTrashSectionState extends State<ServerTrashSection> {
  List<ServerTrashed> _items = const [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(ServerTrashSection old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision || old.session != widget.session) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      final items = await widget.session.trash();
      if (mounted) setState(() => _items = items ?? const []);
    } catch (e) {
      // The page itself says when the server is away.
      debugPrint('Trash of the server not read: $e');
    }
  }

  Future<void> _run(Future<void> Function() op) async {
    final l = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await op();
    } catch (e) {
      if (mounted) {
        setState(
          () => _error =
              e is ServerAdminException && e.code == ServerErrorCode.conflict
              ? l.serverTrashTaken
              : serverErrorText(l, e),
        );
      }
    }
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _restore(ServerTrashed t) => _run(() async {
    await widget.session.restoreTrashed(t);
    widget.onRestored?.call();
  });

  Future<void> _purge(ServerTrashed t) async {
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: l.filesDeleteForever,
      message: l.filesDeleteForeverConfirm(t.name),
      confirmLabel: l.filesDelete,
      confirmKey: const ValueKey('server-trash-confirm'),
    );
    if (ok && mounted) await _run(() => widget.session.purgeTrashed(t));
  }

  /// On a TV the two ways are a menu in words, as in the trash of a source.
  Future<void> _menu(ServerTrashed t, {Offset? origin}) async {
    final l = context.l10n;
    final chosen =
        await showLongPressMenu<Future<void> Function(ServerTrashed)>(
          context,
          label: t.name,
          sectionTitles: [t.name],
          origin: origin,
          sections: [
            [
              LongPressMenuAction(
                value: _restore,
                key: ValueKey('server-trash-restore-${t.ids.first}'),
                icon: Icons.restore_rounded,
                label: l.filesRestore,
              ),
            ],
            [
              LongPressMenuAction(
                value: _purge,
                key: ValueKey('server-trash-delete-${t.ids.first}'),
                icon: Icons.delete_forever_outlined,
                label: l.filesDeleteForever,
                destructive: true,
              ),
            ],
          ],
        );
    if (chosen != null && mounted) await chosen(t);
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty && _error == null) return const SizedBox.shrink();
    final l = context.l10n;
    final tv = KDensity.of(context).isTv;
    return Column(
      key: const ValueKey('server-trash'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RowsHeading(l.filesTrash),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: Text(l.filesTrashHint, style: rowDetailStyle(context)),
        ),
        for (final t in _items)
          ThingRow(
            key: ValueKey('server-trash-${t.ids.first}'),
            onTap: tv && !_busy ? () => unawaited(_menu(t)) : null,
            onMenu: _busy ? null : (at) => unawaited(_menu(t, origin: at)),
            trailing: tv ? const RowChevron() : null,
            picture: ThingPicture(
              icon: t.isFolder ? Icons.folder_rounded : Icons.movie_outlined,
            ),
            title: t.name,
            detail: [
              if (t.folder.isNotEmpty) t.folder,
              l.serverTrashDaysLeft(t.daysLeft(DateTime.now())),
            ].join(' · '),
            actions: tv
                ? const []
                : [
                    RowButton(
                      key: ValueKey('server-trash-restore-${t.ids.first}'),
                      icon: Icons.restore_rounded,
                      label: l.filesRestore,
                      onPressed: _busy ? null : () => _restore(t),
                    ),
                    RowButton(
                      key: ValueKey('server-trash-delete-${t.ids.first}'),
                      icon: Icons.delete_forever_outlined,
                      label: l.filesDeleteForever,
                      destructive: true,
                      onPressed: _busy ? null : () => _purge(t),
                    ),
                  ],
          ),
        if (_error case final e?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: CalmErrorText(
              e,
              textKey: const ValueKey('server-trash-error'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
