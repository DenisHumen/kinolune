// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart';
import 'source_browser.dart';
import 'source_manager.dart' show ManagedSource;
import 'source_text.dart' show sourceTwinPlace;

/// A folder of a source, relative to its root; `''` is the whole source.
typedef FolderOfSource = ({String sourceId, String dir});

/// What the tests and the catalog call the window and its rows: each place has
/// names of its own.
typedef FolderPickerKeys = ({
  Key window,
  Key ok,
  Key error,
  Key Function(String id) source,
  Key Function(String path) entry,
});

/// Picks a source, then a folder in it, by browsing (UI-034): the source's
/// folders as the file browser reads them (live, else what the library
/// knows). Pops a [FolderOfSource]. For a personal library and for the folders
/// a profile may see.
class FolderPicker extends StatefulWidget {
  const FolderPicker({
    super.key,
    required this.title,
    required this.keys,
    this.sources,
  });

  final String title;

  final FolderPickerKeys keys;

  /// Null: all of the app, as they come.
  final List<ManagedSource>? sources;

  @override
  State<FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<FolderPicker> {
  ManagedSource? _source;
  String _dir = '';
  List<BrowseEntry>? _entries;
  Object? _error;
  SourceBrowser? _browser;

  List<ManagedSource> _sourcesOf(AppServices s) =>
      widget.sources ?? s.managedSources;

  @override
  void initState() {
    super.initState();
    // One source: straight into it.
    final sources = _sourcesOf(Services.read(context));
    if (sources.length == 1) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _open(sources.single, ''),
      );
    }
  }

  Future<void> _open(ManagedSource source, String dir) async {
    if (!mounted) return;
    final services = Services.read(context);
    final browser = _browser ??= SourceBrowser.of(
      services.library,
      services.sourceManager,
    );
    setState(() {
      _source = source;
      _dir = dir;
      _entries = null;
      _error = null;
    });
    try {
      await for (final listing in browser.listings(source, dir)) {
        if (!mounted || _source != source || _dir != dir) return;
        final folders = [
          for (final e in listing.entries)
            if (e.isFolder && !isHiddenName(e.name)) e,
        ]..sort((a, b) => naturalKey(a.name).compareTo(naturalKey(b.name)));
        setState(() {
          _entries = folders;
          // Out of reach is not «no folders inside».
          _error = folders.isEmpty ? listing.liveError : null;
        });
      }
    } catch (e) {
      if (mounted && _source == source && _dir == dir) {
        setState(() => _error = e);
      }
    }
  }

  void _up() {
    final source = _source;
    if (source == null) return;
    if (_dir.isEmpty) {
      if (_sourcesOf(Services.read(context)).length > 1) {
        setState(() => _source = null);
      }
      return;
    }
    final i = _dir.lastIndexOf('/');
    unawaited(_open(source, i < 0 ? '' : _dir.substring(0, i)));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final sources = _sourcesOf(services);
    final source = _source;
    final entries = _entries;
    Widget row(
      Key key,
      IconData icon,
      String title,
      VoidCallback onTap, {
      String? detail,
    }) => ThingRow(
      key: key,
      picture: ThingPicture(icon: icon, size: 40),
      title: title,
      detail: detail,
      trailing: const RowChevron(),
      onTap: onTap,
    );
    final List<Widget> rows;
    if (source == null) {
      rows = [
        // UI-076: on the first screen they may not be read yet.
        if (sources.isEmpty)
          services.managedSourcesKnown
              ? Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    l.settingsNoSources,
                    style: rowDetailStyle(context),
                  ),
                )
              : const WorkWaiting(rows: 3),
        for (final s in sources)
          row(
            widget.keys.source(s.id),
            Icons.storage_rounded,
            l.placeName(s.name),
            () => _open(s, ''),
            detail: sourceTwinPlace(l, s, sources),
          ),
      ];
    } else if (_error != null) {
      rows = [
        WorkNotice(
          icon: Icons.cloud_off_outlined,
          text: l.personalFolderListFailed,
          textKey: widget.keys.error,
        ),
      ];
    } else if (entries == null) {
      rows = const [WorkWaiting(rows: 4)];
    } else if (entries.isEmpty) {
      rows = [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            l.personalFolderNoSubfolders,
            style: rowDetailStyle(context),
          ),
        ),
      ];
    } else {
      rows = [
        for (final e in entries)
          row(
            widget.keys.entry(e.relPath),
            Icons.folder_outlined,
            e.name,
            () => _open(source, e.relPath),
          ),
      ];
    }
    final canGoUp = source != null && (_dir.isNotEmpty || sources.length > 1);
    return FormWindow(
      key: widget.keys.window,
      place: (source?.id, _dir),
      padded: false,
      title: source == null
          ? widget.title
          : (_dir.isEmpty
                ? l.placeName(source.name)
                : '${l.placeName(source.name)} / $_dir'),
      lead: source == null
          ? l.personalFolderPickSource
          : (_dir.isEmpty
                ? l.personalFolderWholeSource
                : l.personalFolderPickHint),
      onUp: canGoUp ? _up : null,
      onBack: canGoUp ? _up : null,
      main: source == null
          ? null
          : FormAction(
              key: widget.keys.ok,
              icon: Icons.check_rounded,
              label: l.personalFolderChoose,
              onPressed: () =>
                  Navigator.pop(context, (sourceId: source.id, dir: _dir)),
            ),
      children: rows,
    );
  }
}
