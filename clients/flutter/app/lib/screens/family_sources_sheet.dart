// SPDX-License-Identifier: MPL-2.0
//
// A card of the united catalog of the user's servers (SRV-025): one work,
// one or more servers that have it. Opening it asks which server to play
// from when there are several; with one, or with the same file on all of
// them (LIB-034), it plays at once. A show lists
// its servers (its episodes come with the scan of the source).

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_family.dart';
import 'playback.dart' show playLooseFile;
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../theme/kinolune_theme.dart';
import '../widgets/device_art.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';

/// Opens [item], a card of the united catalog.
Future<void> openFamilyTitle(BuildContext context, LibraryItem item) async {
  final family = Services.read(context).serverFamily;
  final title = family?.titleOf(item.id);
  if (family == null || title == null) return;
  final choices = title.choices;
  if (title.kind == ItemKind.movie && choices.length == 1) {
    return playFamilySource(context, title, choices.single);
  }
  final picked = await showKForm<FamilySource>(
    context: context,
    maxWidth: 460,
    builder: (_) => FamilySourcesDialog(title: title),
  );
  if (picked == null || !context.mounted) return;
  await playFamilySource(context, title, picked);
}

/// Plays [source] of [title] through the core's stream proxy, or the same
/// file from the next server when that one has just gone.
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
  for (final way in title.waysTo(source)) {
    try {
      uri = await family?.link.streamUri(way);
    } catch (_) {
      uri = null;
    }
    if (uri != null) break;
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
    final playable = title.kind == ItemKind.movie;
    final sources = playable ? title.choices : title.sources;
    final name = title.year == null
        ? title.title
        : '${title.title} (${title.year})';
    return FormWindow(
      key: const ValueKey('family-sources'),
      title: name,
      lead: playable
          ? l.familySourcesPick(sources.length)
          : l.familySourcesShow(title.sources.length),
      padded: false,
      children: [
        for (final (i, s) in sources.indexed)
          ThingRow(
            key: ValueKey('family-source-${s.serverId}'),
            autofocus: i == 0,
            picture: const DeviceArt(kind: SyncDeviceKind.server, height: 44),
            title: s.serverName.isEmpty ? l.familyServerUnnamed : s.serverName,
            detail: s.path,
            trailing: playable
                ? Builder(
                    builder: (context) => Icon(
                      Icons.play_arrow_rounded,
                      color: RowInk.of(context) ?? KColors.textPrimary,
                    ),
                  )
                : null,
            onTap: () => Navigator.of(context).pop(playable ? s : null),
          ),
      ],
    );
  }
}
