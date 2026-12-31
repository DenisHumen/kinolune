// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../review/review_inbox_screen.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/form_window.dart';
import '../widgets/format.dart';

typedef _FixMatch = ({String? title, int? year, int? tmdbId});

/// Manual match correction: title/year or a TMDB id (contract `fixMatch`).
///
/// With the review inbox (META-016) it opens the item's review page
/// instead: its candidates, manual search by title and year, «Это не
/// фильм».
Future<void> showFixMatchDialog(BuildContext context, LibraryItem item) async {
  if (await showReviewForItem(context, item) || !context.mounted) return;
  final result = await showKForm<_FixMatch>(
    context: context,
    builder: (_) => _FixMatchDialog(item: item),
  );
  if (result == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final updated = context.l10n.fixMatchUpdated;
  await Services.read(context).library.fixMatch(
    item.id,
    tmdbId: result.tmdbId,
    title: result.title,
    year: result.year,
  );
  messenger?.showSnackBar(SnackBar(content: Text(updated)));
}

class _FixMatchDialog extends StatefulWidget {
  const _FixMatchDialog({required this.item});
  final LibraryItem item;

  @override
  State<_FixMatchDialog> createState() => _FixMatchDialogState();
}

class _FixMatchDialogState extends State<_FixMatchDialog> {
  late final _title = TextEditingController(text: widget.item.title);
  late final _year = TextEditingController(
    text: widget.item.year?.toString() ?? '',
  );
  final _tmdb = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _year.dispose();
    _tmdb.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    void save() => Navigator.pop<_FixMatch>(context, (
      title: _title.text.trim().isEmpty ? null : _title.text.trim(),
      year: int.tryParse(_year.text.trim()),
      tmdbId: int.tryParse(_tmdb.text.trim()),
    ));
    return FormWindow(
      key: const ValueKey('fix-match'),
      title: l.commonFixMatch,
      lead: displayFilePath(l, widget.item.filePath),
      main: FormAction(
        key: const ValueKey('fix-match-save'),
        icon: Icons.check_rounded,
        onPressed: save,
        label: l.commonSave,
      ),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: KField(
                label: l.fixMatchFieldTitle,
                controller: _title,
                autofocus: true,
                onSubmitted: (_) => save(),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 96,
              child: KField(
                label: l.fixMatchFieldYear,
                controller: _year,
                keyboardType: TextInputType.number,
                onSubmitted: (_) => save(),
              ),
            ),
          ],
        ),
        KField(
          label: l.fixMatchFieldTmdbId,
          controller: _tmdb,
          keyboardType: TextInputType.number,
          help: l.fixMatchTmdbHelper,
          onSubmitted: (_) => save(),
        ),
      ],
    );
  }
}
