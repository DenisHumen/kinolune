// SPDX-License-Identifier: MPL-2.0
//
// UI-035: the trash of a source (ADR-0104: `/.kinolune-trash` in the source
// itself, kept 30 days). Restore puts an entry back where it was; delete
// forever and «Очистить» ask first, since they cannot be undone.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart' show NameConflict, TrashEntry;

import '../l10n/l10n.dart';
import '../personal/personal_screen.dart' show PersonalLockGuard;
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import 'files_controller.dart';
import 'file_list.dart';
import 'file_size.dart';
import 'files_dialogs.dart';
import '../widgets/thing_row.dart';
import '../widgets/focusable.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/work_page.dart';

class FilesTrashScreen extends StatefulWidget {
  const FilesTrashScreen({
    super.key,
    required this.sourceId,
    required this.sourceName,
  });

  final int sourceId;
  final String sourceName;

  @override
  State<FilesTrashScreen> createState() => _FilesTrashScreenState();
}

class _FilesTrashScreenState extends State<FilesTrashScreen> {
  List<TrashEntry>? _items;
  Object? _error;
  FilesController? _files;
  var _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final f = Services.of(context).filesControl;
    if (identical(f, _files)) return;
    _files = f;
    unawaited(_open());
  }

  /// Old items go first (the 30-day purge), then the list.
  Future<void> _open() async {
    try {
      await _files?.files.purgeTrash(widget.sourceId);
    } catch (_) {}
    await _load();
  }

  Future<void> _load() async {
    final f = _files;
    if (f == null) return;
    try {
      final items = await f.files.trashList(widget.sourceId);
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _run(Future<void> Function() op) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(filesErrorText(context.l10n, e))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  Future<bool> _confirm(String title, String text, String action) {
    // BUG-267: the question goes with a personal library that locks.
    final personal = PersonalLockGuard.libraryOf(context);
    return confirmDestructive(
      context,
      title: title,
      message: text,
      confirmLabel: action,
      confirmKey: const ValueKey('files-confirm-ok'),
      around: (window) => PersonalLockGuard.around(personal, window),
    );
  }

  Future<void> _restore(TrashEntry t) async {
    final f = _files!;
    final parent = t.original.contains('/')
        ? t.original.substring(0, t.original.lastIndexOf('/'))
        : '';
    final conflict = await conflictFor(context, f, widget.sourceId, parent, [
      t.name,
    ]);
    if (conflict == null || conflict == NameConflict.skip) return;
    await _run(() async {
      final out = await f.files.restore(
        widget.sourceId,
        t.id,
        conflict: conflict,
      );
      await f.afterWrite(widget.sourceId, out);
    });
  }

  Future<void> _deleteForever(TrashEntry t) async {
    final l = context.l10n;
    if (!await _confirm(
      l.filesDeleteForever,
      l.filesDeleteForeverConfirm(t.name),
      l.filesDelete,
    )) {
      return;
    }
    await _run(() => _files!.files.deleteFromTrash(widget.sourceId, t.id));
  }

  /// On a TV the two ways are a menu in words: beside each other they were
  /// two signs of one colour under the remote.
  Future<void> _menu(TrashEntry t, {Offset? origin, Rect? anchor}) async {
    final l = context.l10n;
    final chosen = await showLongPressMenu<Future<void> Function(TrashEntry)>(
      context,
      label: t.name,
      sectionTitles: [t.name],
      origin: origin,
      anchor: anchor,
      sections: [
        [
          LongPressMenuAction(
            value: _restore,
            key: ValueKey('files-restore-${t.id}'),
            icon: Icons.restore_rounded,
            label: l.filesRestore,
          ),
        ],
        [
          LongPressMenuAction(
            value: _deleteForever,
            key: ValueKey('files-forever-${t.id}'),
            icon: Icons.delete_forever_outlined,
            label: l.filesDeleteForever,
            destructive: true,
          ),
        ],
      ],
    );
    if (chosen != null && mounted) await chosen(t);
  }

  Future<void> _empty() async {
    final l = context.l10n;
    final n = _items?.length ?? 0;
    if (n == 0) return;
    if (!await _confirm(
      l.filesEmptyTrash,
      l.filesEmptyTrashConfirm(n),
      l.filesDelete,
    )) {
      return;
    }
    await _run(() async {
      await _files!.files.emptyTrash(widget.sourceId);
      _files!.changed();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final locale = Localizations.localeOf(context);
    final items = _items;
    final columns = !d.isCompact(context);
    final Widget body;
    if (_error != null) {
      body = SliverToBoxAdapter(
        child: WorkFailed(
          text: l.browserError,
          detail: filesErrorText(l, _error!),
          action: KButton(
            autofocus: d.isTv,
            icon: Icons.refresh_rounded,
            onPressed: _load,
            label: l.filesRetry,
          ),
        ),
      );
    } else if (items == null) {
      body = const SliverToBoxAdapter(child: WorkWaiting(rows: 4));
    } else if (items.isEmpty) {
      body = SliverToBoxAdapter(
        child: WorkEmpty(
          key: const ValueKey('files-trash-empty'),
          icon: Icons.delete_outline_rounded,
          title: l.filesTrashEmpty,
          message: l.filesTrashHint,
          action: workWayOut(context),
        ),
      );
    } else {
      body = SliverList.list(
        key: const ValueKey('files-trash-list'),
        children: [
          for (final (i, t) in items.indexed)
            ThingRow(
              key: ValueKey('files-trash-${t.id}'),
              autofocus: d.isTv && i == 0,
              onTap: d.isTv && !_busy ? () => unawaited(_menu(t)) : null,
              onMenu: _busy ? null : (at) => unawaited(_menu(t, origin: at)),
              trailing: d.isTv ? const RowChevron() : null,
              picture: ThingPicture(
                icon: t.isFolder ? Icons.folder_rounded : fileIcon(t.name),
              ),
              title: t.name,
              detail: [
                if (t.original.contains('/'))
                  t.original
                      .substring(0, t.original.lastIndexOf('/'))
                      .split('/')
                      .map(l.placeName)
                      .join('/'),
                if (!t.isFolder && !columns) fileSize(l, locale, t.sizeBytes),
                l.filesDeletedOn(
                  DateFormat.yMMMd(locale.toLanguageTag()).format(t.deletedAt),
                ),
              ].join(' · '),
              facts: columns
                  ? [
                      (
                        text: t.isFolder
                            ? ''
                            : fileSize(l, locale, t.sizeBytes),
                        width: 84,
                      ),
                    ]
                  : const [],
              actions: d.isTv
                  ? const []
                  : [
                      RowButton(
                        key: ValueKey('files-restore-${t.id}'),
                        label: l.filesRestore,
                        icon: Icons.restore_rounded,
                        onPressed: _busy ? null : () => _restore(t),
                      ),
                      RowButton(
                        key: ValueKey('files-forever-${t.id}'),
                        label: l.filesDeleteForever,
                        icon: Icons.delete_forever_outlined,
                        destructive: true,
                        onPressed: _busy ? null : () => _deleteForever(t),
                      ),
                    ],
            ),
        ],
      );
    }
    final any = items?.isNotEmpty ?? false;
    return WorkPage(
      key: const ValueKey('files-trash-page'),
      title: l.filesTrashOf(widget.sourceName),
      under: any
          ? Text(l.filesTrashHint, style: rowDetailStyle(context))
          : null,
      actions: [
        if (any)
          KButton(
            key: const ValueKey('files-empty-trash'),
            destructive: true,
            onPressed: _busy ? null : _empty,
            icon: Icons.delete_sweep_outlined,
            label: l.filesEmptyTrash,
          ),
      ],
      slivers: [body],
    );
  }
}
