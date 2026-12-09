// SPDX-License-Identifier: MPL-2.0
//
// A card of the united catalog of the user's servers (SRV-025): one work,
// one or more servers that have it. Opening it asks which server to play
// from when there are several; with one, it plays at once. A show lists
// its servers (its episodes come with the scan of the source).

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_family.dart';
import 'playback.dart' show playLooseFile;
import '../widgets/k_overlays.dart';

/// Opens [item], a card of the united catalog.
Future<void> openFamilyTitle(BuildContext context, LibraryItem item) async {
  final family = Services.read(context).serverFamily;
  final title = family?.titleOf(item.id);
  if (family == null || title == null) return;
  if (title.kind == ItemKind.movie && title.sources.length == 1) {
    return playFamilySource(context, title, title.sources.single);
  }
  final picked = await showKDialog<FamilySource>(
    context: context,
    builder: (_) => FamilySourcesDialog(title: title),
  );
  if (picked == null || !context.mounted) return;
  await playFamilySource(context, title, picked);
}

/// Plays [source] of [title] through the core's stream proxy.
Future<void> playFamilySource(
  BuildContext context,
  FamilyTitle title,
  FamilySource source,
) async {
  final services = Services.read(context);
  final family = services.serverFamily;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l = context.l10n;
  String? uri;
  try {
    uri = await family?.link.streamUri(source);
  } catch (_) {
    uri = null;
  }
  if (!context.mounted) return;
  if (uri == null) {
    messenger?.showSnackBar(SnackBar(content: Text(l.familySourceGone)));
    // The server may have just gone: the next read hides it.
    await family?.refresh(title.kind);
    return;
  }
  await playLooseFile(
    context,
    PlayRequest(uri: uri, title: title.title, durationMs: title.durationMs),
    audio: false,
  );
}

/// «Где смотреть»: the servers that have a title.
class FamilySourcesDialog extends StatelessWidget {
  const FamilySourcesDialog({super.key, required this.title});

  final FamilyTitle title;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final playable = title.kind == ItemKind.movie;
    final name = title.year == null
        ? title.title
        : '${title.title} (${title.year})';
    return SimpleDialog(
      key: const ValueKey('family-sources'),
      title: Text(name),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            playable
                ? l.familySourcesPick(title.sources.length)
                : l.familySourcesShow(title.sources.length),
            style: theme.textTheme.bodyMedium,
          ),
        ),
        for (final (i, s) in title.sources.indexed)
          ListTile(
            key: ValueKey('family-source-${s.serverId}'),
            autofocus: i == 0,
            leading: const Icon(Icons.dns_outlined),
            title: Text(
              s.serverName.isEmpty ? l.familyServerUnnamed : s.serverName,
            ),
            subtitle: Text(
              s.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: playable ? const Icon(Icons.play_arrow_rounded) : null,
            onTap: () => Navigator.of(context).pop(playable ? s : null),
          ),
      ],
    );
  }
}
