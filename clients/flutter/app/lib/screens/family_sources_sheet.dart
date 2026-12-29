// SPDX-License-Identifier: MPL-2.0
//
// A card of the united catalog of the user's servers (SRV-025): one work,
// one or more servers that have it. It is there only until the library has
// the title itself, so opening it takes the title into the library first and
// then opens its ordinary page, with episodes and downloads (BUG-415). When
// that takes too long, a movie can still be played from the server: with
// several different files the person picks one (LIB-034).

import 'dart:async';

import 'package:pa_design/pa_design.dart' show PaMoonRing;
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_family.dart';
import 'playback.dart' show playLooseFile;
import 'routes.dart' show openItem;
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../theme/kinolune_theme.dart';
import '../widgets/device_art.dart';
import '../widgets/form_window.dart';
import '../widgets/reach_art.dart';
import '../widgets/thing_row.dart';

/// Opens the page of [item], a card of the united catalog.
Future<void> openFamilyTitle(BuildContext context, LibraryItem item) =>
    _take(context, item, (context, own) async => openItem(context, own));

/// Plays [item], a card of the united catalog, as a title of the library.
Future<void> playFamilyTitle(
  BuildContext context,
  LibraryItem item,
  Future<void> Function(BuildContext context, LibraryItem own) play,
) => _take(context, item, play);

/// Titles that are being taken into the library: a second press is the same.
final _taking = <String>{};

/// What a wait shorter than this shows nothing of.
const _quick = Duration(milliseconds: 300);

Future<void> _take(
  BuildContext context,
  LibraryItem item,
  Future<void> Function(BuildContext context, LibraryItem own) then,
) async {
  final services = Services.read(context);
  final family = services.serverFamily;
  final title = family?.titleOf(item.id);
  if (family == null || title == null) return;
  // UI-085: nobody to ask. The server is tried again at once.
  if (services.outOfReach.contains(item.id)) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(outOfReachText(services, context.l10n, item.filePath)),
      ),
    );
    for (final s in title.sources) {
      if (s.sourceId case final id?) {
        services.availability.retry('source:$id'); // l10n-ignore
      }
    }
    return;
  }
  if (!_taking.add(item.id)) return;
  try {
    final found = _ownItem(services, family, title);
    var waits = true;
    unawaited(found.whenComplete(() => waits = false));
    await Future.any([found, Future<void>.delayed(_quick)]);
    if (!context.mounted) return;
    LibraryItem? own;
    if (waits) {
      var closed = false;
      final navigator = Navigator.of(context, rootNavigator: true);
      final window = showKForm<void>(
        context: context,
        maxWidth: 460,
        builder: (_) => _FamilyOpening(title: title),
      ).whenComplete(() => closed = true);
      own = await found;
      // Closed by hand: the person does not wait any more.
      if (closed) return;
      navigator.pop();
      await window;
    } else {
      own = await found;
    }
    if (!context.mounted) return;
    if (own != null) return await then(context, own);
    await _pickSource(context, title);
  } finally {
    _taking.remove(item.id);
  }
}

/// [title] in the app's own library, from the first server that gives it.
Future<LibraryItem?> _ownItem(
  AppServices services,
  ServerFamily family,
  FamilyTitle title,
) async {
  for (final source in title.sources) {
    try {
      final id = await family.link.itemOf(title, source);
      if (id == null) continue;
      final own = await services.library.item(id);
      if (own == null) continue;
      // Pictures, lengths and the rest of the server come after it.
      if (source.sourceId case final server?) {
        unawaited(
          family.link
              .recheck(server)
              .catchError((Object e) => debugPrint('Server not checked: $e')),
        );
      }
      final poster = title.posterPath;
      return own.storedPosterUrl == null && poster != null
          ? own.withPoster(Uri.file(poster).toString())
          : own;
    } on Object catch (e) {
      debugPrint('Title not taken from ${source.serverId}: $e');
    }
  }
  return null;
}

/// The library does not have [title] yet: where to watch it from.
Future<void> _pickSource(BuildContext context, FamilyTitle title) async {
  final picked = await showKForm<FamilySource>(
    context: context,
    maxWidth: 460,
    builder: (_) => FamilySourcesDialog(title: title),
  );
  if (picked == null || !context.mounted) return;
  await playFamilySource(context, title, picked);
}

/// The wait for a page that is still being made.
class _FamilyOpening extends StatelessWidget {
  const _FamilyOpening({required this.title});

  final FamilyTitle title;

  @override
  Widget build(BuildContext context) => FormWindow(
    key: const ValueKey('family-opening'),
    title: title.title,
    lead: context.l10n.familyOpening,
    children: const [
      Center(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: SizedBox.square(dimension: 40, child: PaMoonRing(busy: true)),
        ),
      ),
    ],
  );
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
    // The server may have just gone: the next read says so.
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
