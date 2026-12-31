// SPDX-License-Identifier: MPL-2.0
//
// UI-035 (ADR-0099, ADR-0104): the file view «как в Nextcloud» of a
// writable source or of a personal library's folder: upload from this
// device (gallery or files, several at once, in the background with
// progress), new folder, rename, «Переместить в…» and «Копировать в…»
// (drag and drop onto a folder or a crumb on desktop), delete to the
// trash with «Отменить», and the trash with restore and «Очистить».
// A taken name asks «Оставить оба» (the default) / «Заменить» /
// «Пропустить».

import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassLevel, PaMotion;
import 'package:pa_library/pa_library.dart'
    show FileEntry, FileOutcome, FilesError, FilesException, NameConflict;

import '../l10n/l10n.dart';
import '../library/library_queries.dart' show compareNames;
import '../notices/notice_room.dart';
import '../personal/personal_screen.dart' show PersonalLockGuard;
import '../platform/form_factor.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'files_controller.dart';
import 'files_dialogs.dart';
import 'file_list.dart';
import 'file_size.dart';
import 'files_trash_screen.dart';
import 'uploads_panel.dart';
import '../widgets/k_overlays.dart';
import '../widgets/undo_snack.dart' show kUndoSnackDuration;
import '../widgets/thing_row.dart';
import '../widgets/k_waiting.dart';
import '../widgets/k_window.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/work_page.dart';

/// Picks local files to upload: `media` (gallery: photos and videos) or
/// any file. Tests replace it.
typedef PickUploads = Future<List<UploadRequest>> Function({
  required bool media,
  String? title,
});

/// The system pickers (several files at once). On Android and iOS the
/// picker hands copies in the app's cache, so they are deleted after the
/// upload.
Future<List<UploadRequest>> systemPickUploads({
  required bool media,
  String? title,
}) async {
  final picked = await FilePicker.pickFiles(
    // BUG-183: «Select File» on Windows and Linux otherwise.
    dialogTitle: title,
    type: media ? FileType.media : FileType.any,
  );
  final copies = Platform.isAndroid || Platform.isIOS;
  return [
    for (final f in picked)
      if (f.path case final p?)
        UploadRequest(p, fileName: f.name, ownedCopy: copies),
  ];
}

/// The picker the file view uses ([systemPickUploads] unless a test sets
/// another one).
PickUploads pickUploads = systemPickUploads;

/// Opens the file view of [sourceId] at [dir]. [root] is the top the view
/// may go up to (a personal library's folder); [title] names it. With
/// [personalLibrary] the view closes when that library locks (BUG-267).
Future<void> openFiles(
  BuildContext context, {
  required int sourceId,
  required String sourceName,
  String dir = '',
  String root = '',
  String? title,
  int? personalLibrary,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => PersonalLockGuard.around(
      personalLibrary,
      FilesScreen(
        sourceId: sourceId,
        sourceName: sourceName,
        dir: dir,
        root: root,
        title: title,
      ),
    ),
  ),
);

/// The file view.
class FilesScreen extends StatefulWidget {
  const FilesScreen({
    super.key,
    required this.sourceId,
    required this.sourceName,
    this.dir = '',
    this.root = '',
    this.title,
  });

  final int sourceId;
  final String sourceName;
  final String dir;
  final String root;
  final String? title;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> with NoticeRoomPage {
  late String _dir = widget.dir;
  List<FileEntry>? _entries;
  Object? _error;
  FilesController? _files;
  StreamSubscription<void>? _sub;
  var _busy = false;

  FilesController get files => _files!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final f = Services.of(context).filesControl;
    if (identical(f, _files)) return;
    _sub?.cancel();
    _files = f;
    _sub = f?.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final f = _files;
    if (f == null) return;
    final dir = _dir;
    try {
      final entries = await f.files.list(widget.sourceId, dir);
      entries.sort((a, b) {
        if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
        return compareNames(a.name, b.name);
      });
      if (mounted && dir == _dir) {
        setState(() {
          _entries = entries;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted && dir == _dir) setState(() => _error = e);
    }
  }

  void _go(String dir) {
    setState(() {
      _dir = dir;
      _entries = null;
      _error = null;
    });
    _load();
  }

  bool get _atRoot => _dir == widget.root;

  void _up() {
    if (_atRoot) {
      Navigator.of(context).maybePop();
      return;
    }
    _go(_dir.contains('/') ? _dir.substring(0, _dir.lastIndexOf('/')) : '');
  }

  void _snack(String text, {SnackBarAction? action}) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          // BUG-178: with an action Flutter keeps it until it is pressed.
          persist: false,
          duration: action == null
              ? const Duration(seconds: 4)
              : kUndoSnackDuration,
          action: action,
        ),
      );
  }

  Future<void> _run(Future<void> Function() op) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
    } on FilesException catch (e) {
      if (mounted && e.error != FilesError.cancelled) {
        _snack(filesErrorText(context.l10n, e));
      }
    } catch (e) {
      if (mounted) _snack(filesErrorText(context.l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  // --- actions -----------------------------------------------------------

  void _openTrash() {
    final personal = PersonalLockGuard.libraryOf(context);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PersonalLockGuard.around(
          personal,
          FilesTrashScreen(
            sourceId: widget.sourceId,
            sourceName: widget.sourceName,
          ),
        ),
      ),
    );
  }

  Future<void> _upload({required bool media}) =>
      PersonalLockGuard.hold(() => _pickAndUpload(media: media));

  Future<void> _pickAndUpload({required bool media}) async {
    final List<UploadRequest> picked;
    try {
      picked = await pickUploads(media: media, title: context.l10n.filesUpload);
    } catch (e) {
      if (mounted) _snack(filesErrorText(context.l10n, e));
      return;
    }
    if (picked.isEmpty || !mounted) return;
    await uploadInto(context, files, picked, widget.sourceId, _dir);
  }

  Future<void> _chooseUpload() async {
    if (FormFactorScope.of(context) == FormFactor.desktop) {
      return _upload(media: false);
    }
    final l = context.l10n;
    final media = await showKSheet<bool>(
      context: context,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ThingRow(
                key: const ValueKey('files-upload-gallery'),
                picture: const ThingPicture(icon: Icons.photo_library_outlined),
                title: l.filesFromGallery,
                trailing: const RowChevron(),
                onTap: () => Navigator.pop(c, true),
              ),
              ThingRow(
                key: const ValueKey('files-upload-files'),
                picture: const ThingPicture(icon: Icons.folder_open_outlined),
                title: l.filesFromFiles,
                trailing: const RowChevron(),
                onTap: () => Navigator.pop(c, false),
              ),
            ],
          ),
        ),
      ),
    );
    if (media != null) await _upload(media: media);
  }

  Future<void> _newFolder() async {
    final l = context.l10n;
    final name = await askFileName(
      context,
      title: l.filesNewFolder,
      label: l.filesFolderName,
    );
    if (name == null || !mounted) return;
    final taken = _entries?.any((e) => e.name == name) ?? false;
    var conflict = NameConflict.keepBoth;
    if (taken) {
      final c = await askNameConflict(context, [name], allowReplace: false);
      if (c == null || c == NameConflict.skip) return;
      conflict = c;
    }
    await _run(() async {
      final out = await files.files.createFolder(
        widget.sourceId,
        _dir,
        name,
        conflict: conflict,
      );
      await files.afterWrite(widget.sourceId, out);
    });
  }

  Future<void> _rename(FileEntry e) async {
    final l = context.l10n;
    final name = await askFileName(
      context,
      title: l.filesRename,
      label: l.filesNewName,
      initial: e.name,
    );
    if (name == null || name == e.name || !mounted) return;
    var conflict = NameConflict.keepBoth;
    if (_entries?.any((x) => x.name == name) ?? false) {
      final c = await askNameConflict(context, [name]);
      if (c == null || c == NameConflict.skip) return;
      conflict = c;
    }
    await _run(() async {
      final out = await files.files.rename(
        widget.sourceId,
        e.relPath,
        name,
        conflict: conflict,
      );
      await files.afterWrite(widget.sourceId, out);
    });
  }

  Future<void> _transfer(FileEntry e, {required bool move}) async {
    final pick = await pickFolder(
      context,
      move: move,
      sourceId: widget.sourceId,
      dir: _dir,
      moving: e.isFolder ? e.relPath : null,
    );
    if (pick == null || !mounted) return;
    await _transferTo(
      e,
      pick.sourceId,
      pick.dir,
      move: move,
      place: pick.dir.isEmpty ? pick.name : pick.dir.split('/').last,
    );
  }

  Future<void> _transferTo(
    FileEntry e,
    int toSource,
    String toDir, {
    required bool move,
    String? place,
  }) async {
    final parent = e.relPath.contains('/')
        ? e.relPath.substring(0, e.relPath.lastIndexOf('/'))
        : '';
    final here = toSource == widget.sourceId && toDir == parent;
    if (move && here) return;
    // A copy next to its original is a second one, nothing to ask (BUG-454).
    final conflict = here
        ? NameConflict.keepBoth
        : await conflictFor(context, files, toSource, toDir, [e.name]);
    if (conflict == null || conflict == NameConflict.skip || !mounted) return;
    final progress = ValueNotifier<double?>(null);
    final stopping = ValueNotifier(false);
    final task = 'tr-${DateTime.now().microsecondsSinceEpoch}';
    final l = context.l10n;
    final personal = PersonalLockGuard.libraryOf(context);
    // The work may stop a moment later: the button goes out and the ring
    // turns at once, so the press is seen (BUG-454).
    void stop() {
      if (stopping.value) return;
      stopping.value = true;
      progress.value = null;
      files.files.cancel(task);
    }

    final root = Navigator.of(context, rootNavigator: true);
    final dialog = showKDialog<void>(
      context: context,
      barrierDismissible: false,
      // Back is its only button: the window goes when the work has stopped,
      // never while it goes on unseen (BUG-257). A personal library that
      // locks takes it away (BUG-267).
      builder: (c) => PersonalLockGuard.around(
        personal,
        PopScope(
          canPop: false,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) stop();
          },
          child: KWindow(
            key: const ValueKey('files-transfer'),
            title: move ? l.filesMoving(e.name) : l.filesCopying(e.name),
            actions: [
              ValueListenableBuilder<bool>(
                valueListenable: stopping,
                builder: (_, busy, _) => KButton(
                  autofocus: KDensity.of(c).isTv,
                  onPressed: busy ? null : stop,
                  label: l.commonCancel,
                ),
              ),
            ],
            child: Center(
              child: ValueListenableBuilder<double?>(
                valueListenable: progress,
                builder: (_, v, _) => KWaiting(size: 72, progress: v),
              ),
            ),
          ),
        ),
      ),
    );
    var closed = false;
    unawaited(dialog.whenComplete(() => closed = true));
    await _run(() async {
      try {
        final out = await files.files.transfer(
          taskId: task,
          move: move,
          fromSource: widget.sourceId,
          relPath: e.relPath,
          toSource: toSource,
          toDir: toDir,
          conflict: conflict,
          onProgress: (d, t) {
            if (!stopping.value) progress.value = t > 0 ? d / t : null;
          },
        );
        await files.afterWrite(
          toSource,
          out,
          fromSource: toSource == widget.sourceId ? null : widget.sourceId,
        );
        // The other place is not on the screen: say where it went (BUG-454).
        if (mounted && !here && place != null) {
          _snack(l.filesNowIn(e.name, l.placeName(place)));
        }
      } finally {
        // The page may be gone: its personal library has locked (BUG-267).
        if (!closed && root.mounted) root.pop();
        progress.dispose();
        stopping.dispose();
      }
    });
  }

  Future<void> _trash(FileEntry e) async {
    final l = context.l10n;
    FileOutcome? out;
    await _run(() async {
      out = await files.files.trash(widget.sourceId, e.relPath);
      await files.afterWrite(widget.sourceId, out!);
    });
    if (out == null || !mounted) return;
    _snack(
      l.filesMovedToTrash(e.name),
      action: SnackBarAction(
        key: const ValueKey('files-undo'),
        label: l.filesUndo,
        onPressed: () => _undoTrash(e),
      ),
    );
  }

  Future<void> _undoTrash(FileEntry e) async {
    await _run(() async {
      final items = await files.files.trashList(widget.sourceId);
      final item = items.where((t) => t.original == e.relPath).firstOrNull;
      if (item == null) return;
      final out = await files.files.restore(widget.sourceId, item.id);
      await files.afterWrite(widget.sourceId, out);
    });
  }

  Future<void> _menu(FileEntry e, {Offset? origin, Rect? anchor}) async {
    final l = context.l10n;
    final action = await showLongPressMenu<String>(
      context,
      label: e.name,
      sectionTitles: [e.name],
      origin: origin,
      anchor: anchor ?? (origin == null ? null : origin & Size.zero),
      sections: [
        [
          LongPressMenuAction(
            key: const ValueKey('files-action-rename'),
            value: 'rename',
            icon: Icons.drive_file_rename_outline_rounded,
            label: l.filesRename,
          ),
          LongPressMenuAction(
            key: const ValueKey('files-action-move'),
            value: 'move',
            icon: Icons.drive_file_move_outline,
            label: l.filesMoveTo,
          ),
          LongPressMenuAction(
            key: const ValueKey('files-action-copy'),
            value: 'copy',
            icon: Icons.copy_rounded,
            label: l.filesCopyTo,
          ),
        ],
        [
          LongPressMenuAction(
            key: const ValueKey('files-action-trash'),
            value: 'trash',
            icon: Icons.delete_outline_rounded,
            label: l.filesDelete,
            destructive: true,
          ),
        ],
      ],
    );
    if (!mounted) return;
    return switch (action) {
      'rename' => _rename(e),
      'move' => _transfer(e, move: true),
      'copy' => _transfer(e, move: false),
      'trash' => _trash(e),
      _ => Future.value(),
    };
  }

  // --- build -------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final desktop = FormFactorScope.of(context) == FormFactor.desktop;
    final entries = _entries;
    final works = _files != null;
    final empty = entries != null && entries.isEmpty && _error == null;
    final columns = !d.isCompact(context);
    final Widget body;
    if (!works) {
      body = SliverToBoxAdapter(
        child: WorkEmpty(icon: Icons.folder_off_outlined, title: l.filesTitle),
      );
    } else if (_error != null) {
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
    } else if (entries == null) {
      body = const SliverToBoxAdapter(child: WorkWaiting());
    } else if (entries.isEmpty) {
      body = SliverToBoxAdapter(
        child: WorkEmpty(
          key: const ValueKey('files-empty'),
          icon: Icons.drive_folder_upload_outlined,
          title: l.filesEmptyFolder,
          // A TV has no file pickers: files come from a phone or a computer.
          message: d.isTv ? l.filesEmptyFolderTvHint : l.filesEmptyFolderHint,
          action: d.isTv
              ? null
              : KButton(
                  key: const ValueKey('files-upload-empty'),
                  lens: true,
                  onPressed: _chooseUpload,
                  icon: Icons.upload_rounded,
                  label: l.filesUpload,
                ),
        ),
      );
    } else {
      body = SliverList.builder(
        key: const ValueKey('files-list'),
        itemCount: entries.length,
        itemBuilder: (_, i) => _row(entries[i], desktop, columns, i == 0),
      );
    }
    final steps = pathSteps(
      widget.title ?? widget.sourceName,
      _dir,
      root: widget.root,
    );
    return PopScope(
      canPop: _atRoot,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _up();
      },
      child: WorkPage(
        key: const ValueKey('files-page'),
        backKey: const ValueKey('files-back'),
        backLabel: _atRoot ? null : l.browserUp,
        onBack: _up,
        title: steps.last.name,
        under: _atRoot
            ? null
            : PathLine<FileEntry>(
                key: const ValueKey('files-crumbs'),
                steps: steps,
                keyOf: (p) => ValueKey('files-crumb-$p'),
                onGo: _go,
                onDrop: desktop ? _dropInto : null,
              ),
        actions: [
          RowButton(
            key: const ValueKey('files-new-folder'),
            label: l.filesNewFolder,
            icon: Icons.create_new_folder_outlined,
            filled: true,
            autofocus: d.isTv && empty,
            onPressed: works && !_busy ? _newFolder : null,
          ),
          RowButton(
            key: const ValueKey('files-open-trash'),
            label: l.filesTrash,
            icon: Icons.delete_outline_rounded,
            filled: true,
            onPressed: works ? _openTrash : null,
          ),
          if (works && !d.isTv)
            KButton(
              key: const ValueKey('files-upload'),
              // One white action: the empty folder has its own.
              primary: !empty,
              onPressed: _chooseUpload,
              icon: Icons.upload_rounded,
              label: l.filesUpload,
            ),
        ],
        // The queue and the end of the list stand above the notice card
        // (BUG-355).
        room: noticeRoom,
        floating: switch (_files) {
          final f? => UploadsPanel(controller: f, sourceId: widget.sourceId),
          null => null,
        },
        slivers: [
          if (_busy)
            SliverToBoxAdapter(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Semantics(
                    label: l.commonLoading,
                    child: const KWaiting(size: 24),
                  ),
                ),
              ),
            ),
          body,
        ],
      ),
    );
  }

  Future<void> _dropInto(FileEntry e, String dir) async {
    if (dir == e.relPath || dir.startsWith('${e.relPath}/')) return;
    await _transferTo(e, widget.sourceId, dir, move: true);
  }

  Widget _row(FileEntry e, bool desktop, bool columns, bool first) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final locale = Localizations.localeOf(context);
    final size = e.isFolder ? '' : fileSize(l, locale, e.sizeBytes);
    final when = switch (e.modified) {
      final m? => DateFormat.yMMMd(locale.toLanguageTag()).format(m),
      null => '',
    };
    final icon = e.isFolder ? Icons.folder_rounded : fileIcon(e.name);
    Widget tile({bool dragging = false, bool over = false}) => ThingRow(
      key: ValueKey('files-entry-${e.relPath}'),
      autofocus: d.isTv && first,
      picture: EntryPicture(icon: icon, folder: e.isFolder),
      title: e.name,
      detail: columns
          ? null
          : [size, when].where((s) => s.isNotEmpty).join(' · '),
      facts: columns
          ? [(text: size, width: 84), (text: when, width: 116)]
          : const [],
      enabled: !dragging,
      lit: over,
      // A file has nothing to open here: a press shows what can be done.
      onTap: e.isFolder ? () => _go(e.relPath) : () => _menu(e),
      onMenu: (at) => _menu(e, origin: at),
      actions: [
        Builder(
          builder: (context) => RowButton(
            key: ValueKey('files-menu-${e.relPath}'),
            icon: Icons.more_horiz_rounded,
            label: l.commonMore,
            onPressed: dragging ? null : () => _menu(e, anchor: boxOf(context)),
          ),
        ),
      ],
    );
    if (!desktop) return tile();
    final row = Draggable<FileEntry>(
      data: e,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _DragChip(icon: icon, name: e.name),
      childWhenDragging: tile(dragging: true),
      child: tile(),
    );
    if (!e.isFolder) return row;
    return DragTarget<FileEntry>(
      onWillAcceptWithDetails: (d) =>
          d.data.relPath != e.relPath &&
          !e.relPath.startsWith('${d.data.relPath}/'),
      onAcceptWithDetails: (d) => _dropInto(d.data, e.relPath),
      // The folder it would fall into rises to meet it.
      builder: (_, over, _) => AnimatedScale(
        scale: over.isEmpty ? 1 : PaMotion.of(context).scale(1.015),
        duration: PaMotion.of(context).fast,
        child: over.isEmpty ? row : tile(over: true),
      ),
    );
  }
}

/// What is carried by the pointer: a piece of glass with its name.
class _DragChip extends StatelessWidget {
  const _DragChip({required this.icon, required this.name});

  final IconData icon;
  final String name;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 14, top: 10),
    child: PaGlass(
      level: PaGlassLevel.regular,
      borderRadius: BorderRadius.circular(999),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: KColors.textPrimary),
              const SizedBox(width: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Uploads [picked] into [dir] of [sourceId]: asks once if names are
/// taken there, then queues them; tells how many go.
Future<void> uploadInto(
  BuildContext context,
  FilesController files,
  List<UploadRequest> picked,
  int sourceId,
  String dir, {
  String? placeName,
}) async {
  try {
    final conflict = await conflictFor(
      context,
      files,
      sourceId,
      dir,
      picked.map((p) => p.name),
    );
    if (conflict == null || !context.mounted) return;
    await files.enqueue(
      picked,
      sourceId: sourceId,
      dir: dir,
      conflict: conflict,
    );
  } finally {
    await files.dropUnused(picked);
  }
  // Without a place it is the folder on screen: the queue below shows the
  // same, and a snack bar would lie on its progress (BUG-182).
  if (!context.mounted || placeName == null) return;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(context.l10n.filesUploadingTo(picked.length, placeName)),
      ),
    );
}
