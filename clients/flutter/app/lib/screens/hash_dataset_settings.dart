// SPDX-License-Identifier: MPL-2.0
//
// META-022: the open dataset «file hash → ID» in Settings → Metadata:
// loading it from a file, forgetting it, and the file with the votes of
// this library. Nothing is sent from here: the user reads what is in the
// file, saves it and sends it themselves.

import 'dart:convert' show utf8;
import 'dart:typed_data' show Uint8List;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/focusable.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/settings_tiles.dart';

/// Lets the user choose a dataset; `null` — changed their mind.
typedef HashDatasetPicker = Future<Uint8List?> Function(String title);

/// Saves the votes; returns whether they were saved.
typedef HashVotesSaver = Future<bool> Function(Uint8List bytes, String title);

Future<Uint8List?> _pick(String title) async {
  final file = await FilePicker.pickFile(
    dialogTitle: title,
    type: FileType.custom,
    allowedExtensions: const ['txt'],
  );
  return file == null ? null : await file.readAsBytes();
}

Future<bool> _save(Uint8List bytes, String title) async {
  final uri = await FilePicker.saveFile(
    fileName: 'kinolune-hash-votes.txt', // l10n-ignore
    bytes: bytes,
    mimeType: 'text/plain', // l10n-ignore
    dialogTitle: title,
  );
  return uri != null;
}

/// Hidden when the library cannot use the dataset.
class HashDatasetSettings extends StatefulWidget {
  const HashDatasetSettings({super.key, this.pick = _pick, this.save = _save});

  final HashDatasetPicker pick;
  final HashVotesSaver save;

  @override
  State<HashDatasetSettings> createState() => _HashDatasetSettingsState();
}

class _HashDatasetSettingsState extends State<HashDatasetSettings> {
  LibraryHashDataset? _library;

  /// Pairs in the loaded dataset; `null` until known.
  int? _pairs;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Object library = Services.of(context).library;
    final dataset = library is LibraryHashDataset ? library : null;
    if (identical(dataset, _library)) return;
    _library = dataset;
    _pairs = null;
    _count();
  }

  Future<void> _count() async {
    final library = _library;
    if (library == null) return;
    int? pairs;
    try {
      pairs = await library.hashDatasetLength();
    } catch (_) {
      pairs = null;
    }
    if (mounted && identical(library, _library)) {
      setState(() => _pairs = pairs);
    }
  }

  /// One action at a time; what [action] returns is told to the user.
  Future<void> _run(Future<String?> Function(LibraryHashDataset) action) async {
    final library = _library;
    if (library == null || _busy) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _busy = true);
    String? text;
    try {
      text = await action(library);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _count();
    if (text != null) messenger?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<String?> _load(LibraryHashDataset library) async {
    final l = context.l10n;
    try {
      final bytes = await widget.pick(l.settingsHashDatasetLoad);
      if (bytes == null) return null;
      final r = await library.importHashDataset(bytes);
      return l.settingsHashDatasetLoaded(r.matched);
    } catch (e) {
      debugPrint('hash dataset: $e');
      return l.settingsHashDatasetBad;
    }
  }

  Future<String?> _forget(LibraryHashDataset library) async {
    final l = context.l10n;
    try {
      await library.clearHashDataset();
      return l.settingsHashDatasetForgotten;
    } catch (e) {
      debugPrint('hash dataset: $e');
      return l.settingsHashDatasetFailed;
    }
  }

  Future<String?> _export(LibraryHashDataset library) async {
    final l = context.l10n;
    try {
      final votes = await library.exportHashVotes();
      if (votes.files == 0) return l.settingsHashVotesNone;
      if (!mounted) return null;
      final ok = await showKDialog<bool>(
        context: context,
        builder: (context) => HashVotesDialog(votes: votes),
      );
      if (ok != true) return null;
      final saved = await widget.save(
        utf8.encode(votes.text),
        l.settingsHashVotesSave,
      );
      return saved ? l.settingsHashVotesSaved : null;
    } catch (e) {
      debugPrint('hash votes: $e');
      return l.settingsHashDatasetFailed;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_library == null) return const SizedBox.shrink();
    final l = context.l10n;
    final pairs = _pairs;
    final state = pairs == null || pairs == 0
        ? l.settingsHashDatasetNone
        : l.settingsHashDatasetPairs(pairs);
    // The search finds the row and its buttons together or not at all.
    final buttons = [l.settingsHashDatasetLoad, l.settingsHashVotesMake];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsTile(
          key: const ValueKey('settings-hash-dataset'),
          icon: Icons.fingerprint,
          title: l.settingsHashDatasetTitle,
          subtitle: state,
          also: buttons,
          subtitleLines: 4,
          trailing: const SizedBox.shrink(),
        ),
        // The section shows no signs: the buttons start under the words.
        SettingsExtra(
          words: [l.settingsHashDatasetTitle, state, ...buttons],
          child: Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                key: const ValueKey('settings-hash-dataset-load'),
                onPressed: _busy ? null : () => _run(_load),
                icon: const Icon(Icons.file_open_outlined),
                label: Text(l.settingsHashDatasetLoad),
              ),
              if (pairs != null && pairs > 0)
                TextButton.icon(
                  key: const ValueKey('settings-hash-dataset-forget'),
                  onPressed: _busy ? null : () => _run(_forget),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l.settingsHashDatasetForget),
                ),
              TextButton.icon(
                key: const ValueKey('settings-hash-votes'),
                onPressed: _busy ? null : () => _run(_export),
                icon: const Icon(Icons.how_to_vote_outlined),
                label: Text(l.settingsHashVotesMake),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What is in the file, before it is saved. Pops `true` on «Сохранить».
class HashVotesDialog extends StatelessWidget {
  const HashVotesDialog({super.key, required this.votes});

  final HashVotes votes;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final body = Theme.of(context).textTheme.bodyMedium;
    return KWindow(
      title: l.settingsHashVotesMake,
      maxWidth: 480,
      actions: [
        KButton(
          label: l.commonCancel,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        KButton(
          key: const ValueKey('hash-votes-save'),
          label: l.settingsHashVotesSave,
          primary: true,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text(l.settingsHashVotesInside(votes.files), style: body),
          Text(l.settingsHashVotesRisk, style: body),
          if (votes.open > 0)
            Text(l.settingsHashVotesOpen(votes.open), style: body),
          Text(l.settingsHashVotesNotSent, style: body),
        ],
      ),
    );
  }
}
