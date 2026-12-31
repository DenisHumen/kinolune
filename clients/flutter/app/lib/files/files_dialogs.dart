// SPDX-License-Identifier: MPL-2.0
//
// UI-035: dialogs of the file view — a name, a taken name («Оставить оба»
// first), «Переместить в…» / «Копировать в…» and error texts.

import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart'
    show FileEntry, FilesError, FilesException, NameConflict;

import '../l10n/l10n.dart';
import '../library/library_queries.dart' show compareNames;
import '../personal/personal_screen.dart' show PersonalLockGuard;
import '../services/app_services.dart';
import '../sources/source_manager.dart' show ManagedSource;
import '../sources/source_text.dart' show SourceTypeIcon, sourceTwinPlace;
import 'files_controller.dart';
import '../widgets/k_overlays.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/focusable.dart';
import '../widgets/k_waiting.dart';
import '../widgets/k_window.dart';
import '../widgets/calm_error.dart';
import '../theme/kinolune_theme.dart';

/// The text of a failed file operation.
String filesErrorText(AppLocalizations l, Object e) {
  final kind = e is FilesException ? e.error : FilesError.other;
  return switch (kind) {
    FilesError.notFound => l.filesErrNotFound,
    FilesError.denied => l.filesErrDenied,
    FilesError.readOnly => l.filesErrReadOnly,
    FilesError.exists => l.filesErrExists,
    FilesError.full => l.filesErrFull,
    FilesError.cancelled => l.filesErrCancelled,
    FilesError.unavailable => l.filesErrUnavailable,
    FilesError.inUse => l.filesErrInUse,
    FilesError.invalid => l.filesErrInvalid,
    FilesError.other => l.filesErrOther,
  };
}

/// Asks for a name (a new folder, a rename); null if cancelled or empty.
Future<String?> askFileName(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
}) async {
  // BUG-267: a name out of a personal library goes when the library locks.
  final personal = PersonalLockGuard.libraryOf(context);
  final name = await showKDialog<String>(
    context: context,
    builder: (_) => PersonalLockGuard.around(
      personal,
      _NameDialog(title: title, label: label, initial: initial),
    ),
  );
  final t = name?.trim();
  return t == null || t.isEmpty ? null : t;
}

/// Owns its text controller, so it lives as long as the dialog's route.
class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.label,
    required this.initial,
  });

  final String title;
  final String label;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void initState() {
    super.initState();
    final dot = widget.initial.lastIndexOf('.');
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: dot > 0 ? dot : widget.initial.length,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => KWindow(
    title: widget.title,
    actions: [
      KButton(
        onPressed: () => Navigator.pop(context),
        label: context.l10n.commonCancel,
      ),
      KButton(
        key: const ValueKey('files-name-ok'),
        primary: true,
        onPressed: () => Navigator.pop(context, _controller.text),
        label: context.l10n.commonSave,
      ),
    ],
    child: KField(
      fieldKey: const ValueKey('files-name'),
      label: widget.label,
      controller: _controller,
      autofocus: true,
      gap: 0,
      onSubmitted: (t) => Navigator.pop(context, t),
    ),
  );
}

/// A name is taken: «Оставить оба» (the default, first and focused),
/// «Заменить» (the old one goes to the trash), «Пропустить». [names] are
/// the taken names; null if the dialog was dismissed.
Future<NameConflict?> askNameConflict(
  BuildContext context,
  List<String> names, {
  bool allowReplace = true,
}) {
  final l = context.l10n;
  final personal = PersonalLockGuard.libraryOf(context);
  return showKDialog<NameConflict>(
    context: context,
    builder: (c) => PersonalLockGuard.around(
      personal,
      KWindow(
        key: const ValueKey('files-conflict'),
        title: l.filesConflictTitle,
        message: names.length == 1
            ? l.filesConflictOne(names.single)
            : l.filesConflictMany(names.length),
        actions: const [],
        // Three ways on, each with what comes of it.
        child: FormOutset(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ThingRow(
                key: const ValueKey('files-conflict-keep'),
                autofocus: true,
                picture: const ThingPicture(icon: Icons.filter_none_rounded),
                title: l.filesKeepBoth,
                detail: l.filesKeepBothHint,
                onTap: () => Navigator.pop(c, NameConflict.keepBoth),
              ),
              if (allowReplace)
                ThingRow(
                  key: const ValueKey('files-conflict-replace'),
                  picture: const ThingPicture(icon: Icons.swap_horiz_rounded),
                  title: l.filesReplace,
                  detail: l.filesReplaceHint,
                  onTap: () => Navigator.pop(c, NameConflict.replace),
                ),
              ThingRow(
                key: const ValueKey('files-conflict-skip'),
                picture: const ThingPicture(icon: Icons.block_rounded),
                title: l.filesSkip,
                detail: l.filesSkipHint,
                onTap: () => Navigator.pop(c, NameConflict.skip),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Asks the conflict for [names] about to land in [dir] of [sourceId] if
/// any is taken there; [NameConflict.keepBoth] when none is. Null:
/// cancelled.
Future<NameConflict?> conflictFor(
  BuildContext context,
  FilesController files,
  int sourceId,
  String dir,
  Iterable<String> names, {
  bool allowReplace = true,
}) async {
  List<FileEntry> there;
  try {
    there = await files.files.list(sourceId, dir);
  } catch (_) {
    // The operation reports it; a missing folder has no conflict.
    return NameConflict.keepBoth;
  }
  final taken = {for (final e in there) e.name};
  final clash = [
    for (final n in names)
      if (taken.contains(n)) n,
  ];
  if (clash.isEmpty) return NameConflict.keepBoth;
  if (!context.mounted) return null;
  return askNameConflict(context, clash, allowReplace: allowReplace);
}

/// A folder of a writable source.
typedef FolderPick = ({int sourceId, String dir, String name});

/// «Переместить в…» / «Копировать в…»: browse the folders of the writable
/// sources, starting at [sourceId]/[dir]; [moving] is excluded (a folder
/// cannot go into itself).
Future<FolderPick?> pickFolder(
  BuildContext context, {
  required bool move,
  required int sourceId,
  required String dir,
  String? moving,
}) {
  final personal = PersonalLockGuard.libraryOf(context);
  return showKForm<FolderPick>(
    context: context,
    builder: (_) => PersonalLockGuard.around(
      personal,
      _FolderPicker(move: move, sourceId: sourceId, dir: dir, moving: moving),
    ),
  );
}

class _FolderPicker extends StatefulWidget {
  const _FolderPicker({
    required this.move,
    required this.sourceId,
    required this.dir,
    this.moving,
  });

  final bool move;
  final int sourceId;
  final String dir;
  final String? moving;

  @override
  State<_FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<_FolderPicker> {
  int? _source;
  String _dir = '';
  List<ManagedSource>? _sources;
  List<FileEntry>? _folders;
  Object? _error;

  FilesController get _files => Services.of(context).filesControl!;

  @override
  void initState() {
    super.initState();
    _source = widget.sourceId;
    _dir = widget.dir;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sources == null) {
      _files.writableSources().then((s) {
        if (mounted) setState(() => _sources = s);
      });
      _load();
    }
  }

  Future<void> _load() async {
    final (source, dir) = (_source, _dir);
    bool left() => !mounted || source != _source || dir != _dir;
    if (source == null) return;
    setState(() {
      _folders = null;
      _error = null;
    });
    try {
      final all = await _files.files.list(source, dir);
      final folders = [
        for (final e in all)
          if (e.isFolder &&
              !(source == widget.sourceId && e.relPath == widget.moving))
            e,
      ]..sort((a, b) => compareNames(a.name, b.name));
      if (!left()) setState(() => _folders = folders);
    } catch (e) {
      if (!left()) setState(() => _error = e);
    }
  }

  void _go(int? source, String dir) {
    setState(() {
      _source = source;
      _dir = dir;
    });
    _load();
  }

  /// One folder up; from the first of a source to the list of sources.
  void _up() {
    final cut = _dir.lastIndexOf('/');
    _go(_dir.isEmpty ? null : _source, cut < 0 ? '' : _dir.substring(0, cut));
  }

  String _sourceName(int id) =>
      _sources?.where((s) => s.id == '$id').firstOrNull?.name ?? '';

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final source = _source;
    final folders = _folders;
    final sources = _sources;
    const waiting = Padding(
      padding: EdgeInsets.symmetric(vertical: 28),
      child: Center(child: KWaiting(size: 40)),
    );
    Widget quiet(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Text(text, style: rowDetailStyle(context)),
    );
    final where = source == null
        ? l.filesChooseFolder
        : [
            l.placeName(_sourceName(source)),
            ..._dir.split('/').where((s) => s.isNotEmpty).map(l.placeName),
          ].join(' › ');
    return FormWindow(
      key: const ValueKey('files-picker'),
      title: widget.move ? l.filesMoveTo : l.filesCopyTo,
      place: (source, _dir),
      onUp: source == null ? null : _up,
      padded: false,
      main: FormAction(
        key: const ValueKey('files-pick-here'),
        icon: widget.move ? Icons.drive_file_move_outline : Icons.copy_rounded,
        onPressed: source == null
            ? null
            : () => Navigator.pop(context, (
                sourceId: source,
                dir: _dir,
                name: _sourceName(source),
              )),
        label: widget.move ? l.filesMoveHere : l.filesCopyHere,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 12, 6),
          child: Row(
            children: [
              RowButton(
                key: const ValueKey('files-pick-up'),
                label: l.browserUp,
                icon: Icons.arrow_upward_rounded,
                onPressed: source == null ? null : _up,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  where,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ],
          ),
        ),
        if (source == null) ...[
          if (sources == null)
            waiting
          else
            for (final (i, s) in sources.indexed)
              ThingRow(
                key: ValueKey('files-pick-source-${s.id}'),
                autofocus: d.isTv && i == 0,
                picture: ThingPicture(sign: SourceTypeIcon(s.type)),
                title: context.l10n.placeName(s.name),
                detail: sourceTwinPlace(l, s, sources),
                trailing: const RowChevron(),
                onTap: () => _go(int.parse(s.id), ''),
              ),
        ] else if (_error case final e?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: CalmErrorText(
              filesErrorText(l, e),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          )
        else if (folders == null)
          waiting
        else if (folders.isEmpty)
          quiet(l.filesNoFolders)
        else
          for (final (i, f) in folders.indexed)
            ThingRow(
              key: ValueKey('files-pick-${f.relPath}'),
              autofocus: d.isTv && i == 0,
              picture: const ThingPicture(icon: Icons.folder_rounded),
              title: l.placeName(f.name),
              trailing: const RowChevron(),
              onTap: () => _go(source, f.relPath),
            ),
      ],
    );
  }
}
