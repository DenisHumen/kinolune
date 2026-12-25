// SPDX-License-Identifier: MPL-2.0
//
// Smart playlists (MUS-003 [P1]): the rule editor and the playlist page,
// whose tracks are the rules evaluated over the library right now.

import 'package:material_ui/material_ui.dart';

import '../../features/music/smart_playlists.dart';
import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../widgets/artwork.dart' show kDemoArtScheme;
import '../../widgets/focusable.dart';
import '../../widgets/liquid_tabs.dart';
import '../../widgets/undo_snack.dart';
import '../detail_actions.dart';
import 'music_dialog.dart';
import 'music_pages.dart';
import 'music_widgets.dart' show PlaylistArt, playlistCovers;
import 'playlist_io.dart';

String smartFieldLabel(AppLocalizations l, SmartField f) => switch (f) {
  SmartField.genre => l.musicSmartFieldGenre,
  SmartField.year => l.musicSmartFieldYear,
  SmartField.plays => l.musicSmartFieldPlays,
  SmartField.format => l.musicSmartFieldFormat,
};

String smartOpLabel(AppLocalizations l, SmartOp o) => switch (o) {
  SmartOp.contains => l.musicSmartOpContains,
  SmartOp.notContains => l.musicSmartOpNotContains,
  SmartOp.equals => l.musicSmartOpIs,
  SmartOp.notEquals => l.musicSmartOpIsNot,
  SmartOp.atLeast => l.musicSmartOpAtLeast,
  SmartOp.atMost => l.musicSmartOpAtMost,
};

String smartSortLabel(AppLocalizations l, SmartSort s) => switch (s) {
  SmartSort.title => l.musicSmartSortTitle,
  SmartSort.mostPlayed => l.musicSmartSortMostPlayed,
  SmartSort.recentlyPlayed => l.musicSmartSortRecentlyPlayed,
  SmartSort.year => l.musicSmartSortYear,
};

String smartFormatLabel(AppLocalizations l, String v) => switch (v) {
  smartFormatLossless => l.musicChipLossless,
  smartFormatHiRes => l.musicChipHiRes,
  _ => v.toUpperCase(),
};

/// Opens the editor for a new ([initial] null) or an existing smart
/// playlist and saves the result in the profile's store.
Future<SmartPlaylist?> editSmartPlaylist(
  BuildContext context, {
  SmartPlaylist? initial,
}) async {
  final store = Services.read(context).smartPlaylists;
  final result = await showMusicDialog<SmartPlaylist>(
    context,
    (_) => _SmartEditor(
      initial:
          initial ??
          SmartPlaylist(
            id: store.newId(),
            name: '',
            rules: const [SmartRule(SmartField.genre, SmartOp.contains, '')],
          ),
    ),
  );
  if (result != null) await store.save(result);
  return result;
}

class _RuleDraft {
  _RuleDraft(SmartRule r)
    : field = r.field,
      op = r.op,
      value = TextEditingController(text: r.value);

  SmartField field;
  SmartOp op;
  final TextEditingController value;

  SmartRule get rule => SmartRule(field, op, value.text.trim());
}

class _SmartEditor extends StatefulWidget {
  const _SmartEditor({required this.initial});
  final SmartPlaylist initial;

  @override
  State<_SmartEditor> createState() => _SmartEditorState();
}

class _SmartEditorState extends State<_SmartEditor> {
  late final _name = TextEditingController(text: widget.initial.name);
  late final _limit = TextEditingController(
    text: widget.initial.limit?.toString() ?? '',
  );
  late final List<_RuleDraft> _rules = [
    for (final r in widget.initial.rules) _RuleDraft(r),
  ];
  late bool _matchAll = widget.initial.matchAll;
  late SmartSort _sort = widget.initial.sort;

  @override
  void dispose() {
    _name.dispose();
    _limit.dispose();
    for (final r in _rules) {
      r.value.dispose();
    }
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final limit = int.tryParse(_limit.text.trim());
    Navigator.pop(
      context,
      widget.initial.copyWith(
        name: name,
        rules: [
          for (final r in _rules)
            if (r.field == SmartField.format || r.rule.value.isNotEmpty) r.rule,
        ],
        matchAll: _matchAll,
        sort: _sort,
        limit: () => limit != null && limit > 0 ? limit : null,
      ),
    );
  }

  void _setField(_RuleDraft r, SmartField f) => setState(() {
    r.field = f;
    if (!smartOpsFor(f).contains(r.op)) r.op = smartOpsFor(f).first;
    if (f == SmartField.format) {
      r.value.text = smartFormatLossless;
    } else if (r.value.text == smartFormatLossless ||
        smartFormatValues.contains(r.value.text)) {
      r.value.clear();
    }
  });

  Widget _ruleRow(AppLocalizations l, int i) {
    final r = _rules[i];
    return Padding(
      key: ValueKey('smart-rule-$i'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                MusicPick<SmartField>(
                  key: ValueKey('smart-rule-$i-field'),
                  name: l.musicSmartEdit,
                  value: r.field,
                  values: SmartField.values,
                  label: (f) => smartFieldLabel(l, f),
                  onChanged: (f) => _setField(r, f),
                ),
                MusicPick<SmartOp>(
                  key: ValueKey('smart-rule-$i-op'),
                  name: smartFieldLabel(l, r.field),
                  value: r.op,
                  values: smartOpsFor(r.field),
                  label: (o) => smartOpLabel(l, o),
                  onChanged: (o) => setState(() => r.op = o),
                ),
                if (r.field == SmartField.format)
                  MusicPick<String>(
                    key: ValueKey('smart-rule-$i-format'),
                    name: l.musicSmartFieldFormat,
                    value: smartFormatValues.contains(r.value.text)
                        ? r.value.text
                        : smartFormatLossless,
                    values: smartFormatValues,
                    label: (v) => smartFormatLabel(l, v),
                    onChanged: (v) => setState(() => r.value.text = v),
                  )
                else
                  SizedBox(
                    width: 170,
                    child: MusicField(
                      fieldKey: ValueKey('smart-rule-$i-value'),
                      name: l.musicSmartValue,
                      controller: r.value,
                      number: r.field != SmartField.genre,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          DetailRoundButton(
            icon: Icons.remove_rounded,
            label: l.musicSmartRemoveRule,
            onPressed: () => setState(() => _rules.removeAt(i).value.dispose()),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return MusicDialog(
      title: widget.initial.name.isEmpty ? l.musicSmartNew : l.musicSmartEdit,
      width: 600,
      action: l.musicSmartSave,
      actionKey: const ValueKey('smart-save'),
      onAction: _save,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MusicField(
            fieldKey: const ValueKey('smart-name'),
            name: l.libraryPlaylistName,
            controller: _name,
            autofocus: true,
          ),
          const SizedBox(height: 16),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: LiquidTabs(
              wrap: true,
              children: [
                LiquidTab(
                  key: const ValueKey('smart-match-all'),
                  label: l.musicSmartMatchAll,
                  selected: _matchAll,
                  onTap: () => setState(() => _matchAll = true),
                ),
                LiquidTab(
                  key: const ValueKey('smart-match-any'),
                  label: l.musicSmartMatchAny,
                  selected: !_matchAll,
                  onTap: () => setState(() => _matchAll = false),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          for (var i = 0; i < _rules.length; i++) _ruleRow(l, i),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: KButton(
              key: const ValueKey('smart-add-rule'),
              icon: Icons.add_rounded,
              label: l.musicSmartAddRule,
              onPressed: () => setState(
                () => _rules.add(
                  _RuleDraft(
                    const SmartRule(SmartField.genre, SmartOp.contains, ''),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                l.musicSmartSortBy,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              MusicPick<SmartSort>(
                key: const ValueKey('smart-sort'),
                name: l.musicSmartSortBy,
                value: _sort,
                values: SmartSort.values,
                label: (s) => smartSortLabel(l, s),
                onChanged: (s) => setState(() => _sort = s),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // The name stays beside the number: «50» alone says nothing.
          Wrap(
            spacing: 12,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ExcludeSemantics(
                child: Text(
                  l.musicSmartLimit,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
              SizedBox(
                width: 96,
                child: MusicField(
                  fieldKey: const ValueKey('smart-limit'),
                  name: l.musicSmartLimit,
                  hint: '∞',
                  controller: _limit,
                  number: true,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A smart playlist page: its rules over the library tracks of [index].
class SmartPlaylistScreen extends StatefulWidget {
  const SmartPlaylistScreen({
    super.key,
    required this.index,
    required this.playlistId,
  });

  final MusicIndex index;
  final String playlistId;

  @override
  State<SmartPlaylistScreen> createState() => _SmartPlaylistScreenState();
}

class _SmartPlaylistScreenState extends State<SmartPlaylistScreen> {
  /// Deleted: the page still shows it while it folds back into its cover.
  SmartPlaylist? _last;

  MusicIndex get index => widget.index;

  @override
  Widget build(BuildContext context) {
    final store = Services.read(context).smartPlaylists;
    final l = context.l10n;
    return ValueListenableBuilder<List<SmartPlaylist>>(
      valueListenable: store.playlists,
      builder: (context, lists, _) {
        final p =
            lists.where((x) => x.id == widget.playlistId).firstOrNull ?? _last;
        if (p == null) return const SizedBox.shrink();
        _last = p;
        final tracks = p.evaluate(index.tracks);
        final covers = playlistCovers([
          for (final t in tracks) t.item,
        ], context);
        return TrackListScreen(
          overline: l.musicSmartLabel,
          title: p.name,
          tracks: tracks,
          art: PlaylistArt(name: p.name, covers: covers),
          coverUrl: covers.firstOrNull?.url ?? kDemoArtScheme,
          artSeed: covers.firstOrNull?.seed ?? p.name,
          empty: l.musicSmartNoMatches,
          more: [
            DetailMenuSection([
              DetailMenuEntry(
                key: const ValueKey('smart-edit'),
                label: l.musicSmartEdit,
                icon: Icons.tune_rounded,
                onPick: () => editSmartPlaylist(context, initial: p),
              ),
              DetailMenuEntry(
                key: const ValueKey('smart-export'),
                label: l.musicM3uExport,
                icon: Icons.file_upload_outlined,
                enabled: tracks.isNotEmpty,
                onPick: () => exportM3u(context, p.name, tracks),
              ),
            ]),
            DetailMenuSection([
              DetailMenuEntry(
                key: const ValueKey('smart-delete'),
                label: l.musicSmartDelete,
                icon: Icons.delete_outline_rounded,
                destructive: true,
                // QA-015: at once, with «Отменить» (the files' pattern).
                onPick: () async {
                  final nav = Navigator.of(context);
                  final messenger = ScaffoldMessenger.maybeOf(context);
                  await store.delete(p.id);
                  nav.maybePop();
                  final undone = await showUndoSnack(
                    messenger,
                    message: l.musicSmartDeleted(p.name),
                    undoLabel: l.commonUndo,
                  );
                  if (undone) await store.save(p);
                },
              ),
            ]),
          ],
        );
      },
    );
  }
}
