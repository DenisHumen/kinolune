// SPDX-License-Identifier: MPL-2.0
//
// Context menu of a movie or show (UI-008, UI-063): a long press, a right
// click, the menu key or a held OK. The card lifts into a preview (still,
// title, year, progress, «Продолжить S2 · E5» for a show) over the blurred
// screen, with the entries on a glass panel (widgets/long_press_menu.dart):
// a quick row (Watch or Resume, Trailer, Favourite, Share) and groups under
// it (watch marks, lists, download, details, edit, the link, removal). An
// episode (a «Continue watching» or «Up next» card) gets its own menu:
// play or resume it, its watched mark, «Go to show», its link and file.
// Entries the library cannot do here are left out; what is asked for once in
// a while (fix the match, move to personal media, the file, the link) is a
// level below, behind «Ещё действия» (DSN-054). "Download" makes an offline copy of a network item (NET-019); a
// downloaded one offers «Удалить загрузку» in red at the bottom, with a
// confirmation. Favorites and playlists (LIB-010) need a library with
// [LibraryLists]. "Mark unwatched" clears the watched mark through the
// core (QA-015). Signed in to Trakt (SYNC-011), a movie or show can be
// added to or removed from the Trakt watchlist, and watched marks reach
// Trakt too. A restricted (kid) profile gets no editing and no removal.
// «Удалить» (LIB-029) deletes the files of the item from its source (to
// the source's trash by default) after a confirmation that lists them; it
// is not shown when the source is read only or the library cannot delete.
// «Оценить» puts 1–5 stars of the profile on a movie or show (LIB-022, and
// on Trakt when signed in); «Информация о файле» shows what the probe found
// (container, codecs, HDR, size, path) in a sheet; an episode can mark its
// season or every episode before it (UI-049); a card of «Continue
// watching» or «Up next» can be hidden from Home until played again
// (library/continue_hidden.dart).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_library/pa_library.dart'
    show LibraryLabels, LibraryWatchMarks, Trailer, watchMarksOf;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/continue_hidden.dart';
import '../library/library_queries.dart';
import '../offline/offline_downloads.dart';
import '../offline/offline_ui.dart';
import '../personal/personal_screen.dart' show moveItemToPersonal;
import '../platform/app_links.dart' show AppLink;
import '../platform/form_factor.dart';
import '../platform/share_text.dart';
import '../services/app_services.dart';
import '../sources/jellyfin_link.dart';
import '../trailers/trailer_controller.dart'
    show findTrailer, openTrailerFullScreen;
import '../trailers/trailer_platform.dart'
    show TrailerPlatform, trailerPlayableHere;
import '../trailers/trailer_settings.dart';
import '../trakt/trakt_link.dart';
import '../widgets/artwork.dart';
import '../widgets/format.dart' show episodeCode;
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart' show KButton;
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/local_pictures.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/undo_snack.dart';
import 'detail_actions.dart' show runDetailAction;
import 'detail_sections.dart' show TechInfoSection;
import 'episode_marks.dart' show setEpisodesWatched;
import 'fix_match_dialog.dart';
import 'library_lists_ui.dart';
import 'media_delete_ui.dart';
import 'playback.dart';
import 'routes.dart';

/// Entries of [showLibraryItemMenu].
enum LibraryItemAction {
  play,
  markWatched,
  markUnwatched,
  favorite,
  playlist,
  editMetadata,
  download,
  personal,
  traktWatchlist,
  details,
  copyLink,
  deleteDownload,
  deleteMedia,
  trailer,
  share,
  goToShow,
  rate,
  fileInfo,
  hideContinue,
  markPrevious,
  markSeason,
  playlistRemove,
  playlistUp,
  playlistDown,
  notInterested,
  lessLikeThis,

  /// The second level: what is asked for once in a while.
  more,
}

/// Where the item stands in the user's playlist whose page opened its menu
/// (UI-083): the menu takes it out or moves it by one.
class PlaylistPlace {
  const PlaylistPlace({required this.onRemove, this.onUp, this.onDown});

  final VoidCallback onRemove;

  /// Null at the top.
  final VoidCallback? onUp;

  /// Null at the end.
  final VoidCallback? onDown;
}

/// The menu was opened on a card of «Для вас сейчас» (DSN-018): why the
/// title is there, and how to send it away.
class ForYouPlace {
  const ForYouPlace({required this.onDismiss, this.reason});

  final String? reason;

  /// «Не интересно», with `similar` «Меньше похожего».
  final void Function({required bool similar}) onDismiss;
}

/// Actions that need [LibraryLists] (LIB-010).
const _needLists = {LibraryItemAction.favorite, LibraryItemAction.playlist};

/// Actions a restricted (kid) profile does not get: changes to the
/// library and removals (UI-063).
const _notForKids = {
  LibraryItemAction.editMetadata,
  LibraryItemAction.personal,
  LibraryItemAction.deleteDownload,
  LibraryItemAction.deleteMedia,
};

/// Shows the menu of [item] opened at [position] (global) and runs the
/// chosen action. For an episode, [show] is its show when the caller has
/// it (the preview names it, «Go to show» opens it). [continueAt] is the
/// progress time of a «Continue watching» or «Up next» card: the menu then
/// offers to hide it from Home. [playlist]: opened on a playlist's page,
/// [forYou]: in «Для вас сейчас».
Future<void> showLibraryItemMenu(
  BuildContext context,
  LibraryItem item, {
  required Offset position,
  ItemBadge? badge,
  LibraryItem? show,
  DateTime? continueAt,
  PlaylistPlace? playlist,
  ForYouPlace? forYou,
}) async {
  final l = context.l10n;
  final services = Services.read(context);
  final tv = FormFactorScope.of(context) == FormFactor.tv;
  final locale = Localizations.localeOf(context);
  final language = locale.toLanguageTag();
  final episode = item.kind == ItemKind.episode;
  // A card without the mark does not know: a page of a playlist (BUG-809).
  final watched = badge == null && item.kind != ItemKind.show
      ? (await services.library.progress(item.id))?.watched ?? false
      : badge?.state == WatchState.watched;
  if (!context.mounted) return;
  final lists = libraryListsOf(context);
  // LIB-029: deleting files needs a writable source. Asked first and
  // awaited last, so it runs alongside the other lookups (it is cached
  // per source and bounded by a short wait).
  final kid = services.profileControl.restricted;
  final deleteCheck = kid
      ? Future.value(MediaDeleteOffer.none)
      : mediaDeleteOffer(services.library, [item]);
  final favorite = await _isFavorite(lists, item);
  if (!context.mounted) return;
  // NET-019: a copy of a network item (a show: every episode) when the
  // core runs downloads.
  final offline = services.offline;
  final downloaded = offline?.stateOf(item.id)?.state == OfflineState.done;
  // BUG-334: a show has no file of its own, its network episodes have.
  final (
    toDownload,
    activeEpisode,
  ) = offline == null || item.kind != ItemKind.show
      ? (const <String>[], null)
      : await _episodesToDownload(services.library, offline, item);
  if (!context.mounted) return;
  // BUG-486: on its way already: the entry says so instead of queueing it
  // again.
  final downloading = item.kind == ItemKind.show
      ? (toDownload.isEmpty ? activeEpisode : null)
      : switch (offline?.stateOf(item.id)) {
          final d? when d.state.isActive => d,
          _ => null,
        };
  final downloadable =
      downloading == null &&
      (item.kind == ItemKind.show
          ? toDownload.isNotEmpty
          : offlineCapable(item));
  final marks = watchMarksOf(services.library);
  final missing = {
    if (marks == null) LibraryItemAction.markUnwatched,
    if (lists == null) ..._needLists,
    if (offline == null || !downloadable) LibraryItemAction.download,
  };
  // UI-025: movies and shows move to personal media where the library
  // keeps it; elsewhere the entry is not shown.
  final personal = services.personal != null && item.kind != ItemKind.track;
  // SYNC-011: the Trakt watchlist, for movies and shows when signed in.
  final trakt = services.trakt;
  final traktShown =
      trakt?.account.value != null &&
      (item.kind == ItemKind.movie || item.kind == ItemKind.show);
  final listed = traktShown && await _inTraktWatchlist(trakt!, item);
  // LIB-022: the profile's stars, for movies and shows.
  final labels = switch (services.library) {
    final LibraryLabels x
        when item.kind == ItemKind.movie || item.kind == ItemKind.show =>
      x,
    _ => null,
  };
  final rating = labels == null ? null : await _rating(labels, item);
  // What the probe found: a movie's or an episode's file (a show has many).
  final details = switch (services.library) {
    final LibraryDetails x when item.kind != ItemKind.show => x,
    _ => null,
  };
  // UI-049: an episode marks its season or the episodes before it.
  final episodeMarks = episode && marks != null && item.showId != null;
  // The preview: how far a movie is, where a show goes on.
  final peek = await _peek(services.library, item, badge);
  if (!context.mounted) return;
  final delete = await deleteCheck;
  // A read-only source: «Удалить» greyed out with «только чтение».
  if (delete == MediaDeleteOffer.readOnly) {
    missing.add(LibraryItemAction.deleteMedia);
  }
  if (!context.mounted) return;
  // UI-063: «Trailer» where something can find one (the core or the media
  // server), for movies and shows; nothing is looked up before it is
  // picked. «Share» where a system share menu may be: not on a TV.
  final trailers =
      (item.kind == ItemKind.movie || item.kind == ItemKind.show) &&
      !(services.profileControl.active?.hideArtwork ?? false) &&
      (services.library is LibraryTrailers ||
          services.jellyfin is JellyfinTrailers);
  final started =
      peek.progress != null &&
      (item.kind != ItemKind.show || peek.resume != null);
  bool shown(LibraryItemAction a) => !(kid && _notForKids.contains(a));
  LongPressMenuAction<LibraryItemAction> entry(
    LibraryItemAction a, {
    List<LongPressMenuAction<LibraryItemAction>> more = const [],
  }) => LongPressMenuAction(
    more: more,
    value: a,
    key: ValueKey('item-menu-${a.name}'),
    icon: _icon(a, favorite: favorite, listed: listed),
    label: _label(
      l,
      a,
      favorite: favorite,
      listed: listed,
      started: started,
      rating: rating,
    ),
    ring: a == LibraryItemAction.play,
    progress: a == LibraryItemAction.play ? peek.progress : null,
    enabled: !missing.contains(a),
    note: !missing.contains(a)
        ? null
        : a == LibraryItemAction.download && downloading != null
        ? offlineStateText(l, locale, downloading, offline!.settings)
        // BUG-334: nothing to wait for, the file is here already.
        : a == LibraryItemAction.download
        ? l.libraryMenuOnDevice
        : l.libraryDeleteReadOnlyNote,
    destructive:
        a == LibraryItemAction.deleteDownload ||
        a == LibraryItemAction.deleteMedia,
  );
  List<LongPressMenuAction<LibraryItemAction>> group(
    List<LibraryItemAction> actions,
  ) => [
    for (final a in actions)
      // DSN-054: what this library cannot do is not in the menu; what cannot
      // be done with this title stays with the reason: «Удалить» of a
      // read-only source (BUG-129), «Скачать» of a file that is here
      // (BUG-334).
      if (shown(a) &&
          (!missing.contains(a) ||
              a == LibraryItemAction.deleteMedia ||
              a == LibraryItemAction.download && offline != null))
        entry(a),
  ];
  final rare = group([
    LibraryItemAction.editMetadata,
    if (personal) LibraryItemAction.personal,
    if (details != null) LibraryItemAction.fileInfo,
    LibraryItemAction.copyLink,
  ]);

  final marksGroup = group([
    watched ? LibraryItemAction.markUnwatched : LibraryItemAction.markWatched,
    if (episodeMarks && (item.episode ?? 0) > 1) LibraryItemAction.markPrevious,
    if (episodeMarks) LibraryItemAction.markSeason,
    if (continueAt != null) LibraryItemAction.hideContinue,
    if (!downloaded) LibraryItemAction.download,
  ]);
  final listsGroup = group([
    LibraryItemAction.playlist,
    if (labels != null) LibraryItemAction.rate,
    if (traktShown) LibraryItemAction.traktWatchlist,
  ]);

  final chosen = await showLongPressMenu<LibraryItemAction>(
    context,
    label: l.commonCardMenuLabel(item.title),
    origin: position,
    // The card that rose: an episode's opens its show at its season, like
    // «Details».
    onPreviewTap: () =>
        unawaited(_openDetails(context, services.library, item, show)),
    preview: LongPressMenuPreview(
      art: Builder(
        builder: (context) => Artwork(
          // The art of the card it rose from: an episode without its own
          // still shows its show's (home_feed, home_screen).
          url:
              item.backdropUrl ??
              show?.backdropUrl ??
              posterOf(context, item) ??
              posterOf(context, show),
          seed: item.id,
          style: ArtStyle.backdrop,
          title: item.title,
        ),
      ),
      title: item.title,
      subtitle: episode
          ? [
              if (item.season != null && item.episode != null)
                episodeCode(l, item),
              ?show?.title,
            ].join(' · ')
          : [
              if (item.year case final y?) '$y',
              if (item.originalTitle case final o? when o != item.title) o,
            ].join(' · '),
      progress: peek.progress,
      action: peek.resume == null
          ? null
          : l.showResumeEpisode(episodeCode(l, peek.resume!)),
    ),
    quick: group([
      LibraryItemAction.play,
      if (trailers) LibraryItemAction.trailer,
      LibraryItemAction.favorite,
      if (!tv) LibraryItemAction.share,
    ]),
    // Why the title is offered stands over what sends it away.
    sectionTitles: [forYou?.reason],
    sections: [
      group([
        if (forYou != null) ...[
          LibraryItemAction.notInterested,
          LibraryItemAction.lessLikeThis,
        ],
      ]),
      group([
        if (playlist?.onUp != null) LibraryItemAction.playlistUp,
        if (playlist?.onDown != null) LibraryItemAction.playlistDown,
        if (playlist != null) LibraryItemAction.playlistRemove,
      ]),
      // One entry between two lines is not a group: the marks and the lists
      // stand together until both have something to say.
      if (marksGroup.length == 1 || listsGroup.length == 1)
        [...marksGroup, ...listsGroup]
      else ...[
        marksGroup,
        listsGroup,
      ],
      [
        ...group([
          LibraryItemAction.details,
          if (episode && item.showId != null) LibraryItemAction.goToShow,
        ]),
        if (rare.length > 1)
          entry(LibraryItemAction.more, more: rare)
        else
          ...rare,
      ],
      group([
        if (downloaded) LibraryItemAction.deleteDownload,
        if (delete != MediaDeleteOffer.none) LibraryItemAction.deleteMedia,
      ]),
    ],
  );
  if (chosen == null || !context.mounted) return;
  // BUG-731: a write that failed is told.
  Future<void> told(Future<void> Function() action) => runDetailAction(
    context,
    'Menu action of ${item.id}', // l10n-ignore
    action,
  );
  switch (chosen) {
    case LibraryItemAction.play:
      await playLibraryItem(context, item);
    case LibraryItemAction.markWatched:
      await told(() => markWatched(services.library, item, services: services));
    case LibraryItemAction.markUnwatched when marks != null:
      await told(
        () => markUnwatched(services.library, marks, item, services: services),
      );
    case LibraryItemAction.favorite when lists != null:
      await told(() => setFavorite(context, lists, item, !favorite));
    case LibraryItemAction.playlist when lists != null:
      await told(() => showAddToPlaylistDialog(context, lists, item));
    case LibraryItemAction.editMetadata:
      await showFixMatchDialog(context, item);
    case LibraryItemAction.download:
      item.kind == ItemKind.show
          ? await runOfflineDownload(
              context,
              (o) => o.downloadItems(toDownload),
            )
          : await downloadItem(context, item);
    case LibraryItemAction.deleteDownload:
      await confirmDeleteDownload(context, item.id, item.title);
    case LibraryItemAction.deleteMedia:
      await confirmDeleteMedia(context, item);
    case LibraryItemAction.personal:
      await moveItemToPersonal(context, item);
    case LibraryItemAction.traktWatchlist:
      await _setTraktWatchlist(context, trakt, item, !listed);
    case LibraryItemAction.details:
      await _openDetails(context, services.library, item, show);
    case LibraryItemAction.goToShow:
      await _openShow(context, services.library, item, show);
    case LibraryItemAction.trailer:
      await _playTrailer(context, services, item, language);
    case LibraryItemAction.share:
      final link = AppLink.item(item.id);
      if (await shareText(link, title: item.title)) {
        Haptics.play(HapticEvent.success);
      } else if (context.mounted) {
        await _copyLink(context, link);
      }
    case LibraryItemAction.copyLink:
      await _copyLink(context, AppLink.item(item.id));
    case LibraryItemAction.rate when labels != null:
      await _rate(context, labels, item, rating);
    case LibraryItemAction.fileInfo when details != null:
      await _showFileInfo(context, details, item);
    case LibraryItemAction.hideContinue when continueAt != null:
      await _hideFromContinue(
        context,
        services.continueHidden,
        item,
        continueAt,
      );
    case LibraryItemAction.markPrevious || LibraryItemAction.markSeason:
      await _markEpisodes(
        context,
        services.library,
        item,
        season: chosen == LibraryItemAction.markSeason,
      );
    case LibraryItemAction.playlistRemove:
      playlist?.onRemove();
    case LibraryItemAction.playlistUp:
      playlist?.onUp?.call();
    case LibraryItemAction.playlistDown:
      playlist?.onDown?.call();
    case LibraryItemAction.notInterested:
      forYou?.onDismiss(similar: false);
    case LibraryItemAction.lessLikeThis:
      forYou?.onDismiss(similar: true);
    case LibraryItemAction.more ||
        LibraryItemAction.markUnwatched ||
        LibraryItemAction.favorite ||
        LibraryItemAction.playlist ||
        LibraryItemAction.rate ||
        LibraryItemAction.fileInfo ||
        LibraryItemAction.hideContinue:
      break;
  }
}

/// Copies [link] and says so (also where «Share» has no system menu).
Future<void> _copyLink(BuildContext context, String link) async {
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  await Clipboard.setData(ClipboardData(text: link));
  Haptics.play(HapticEvent.success);
  messenger?.showSnackBar(SnackBar(content: Text(l.libraryMenuLinkCopied)));
}

/// «Trailer»: finds the trailer the way the page does and plays it full
/// screen; a snack bar when there is none.
Future<void> _playTrailer(
  BuildContext context,
  AppServices services,
  LibraryItem item,
  String language,
) async {
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  // A second pick while the first lookup runs starts nothing: one player.
  if (!_trailerLookups.add(item.id)) return;
  // The lookup may reach the internet: say it runs, so the pick is not a
  // dead tap on a slow network or a TV.
  final searching = messenger?.showSnackBar(
    SnackBar(content: Text(l.libraryMenuTrailerSearching)),
  );
  Trailer? trailer;
  try {
    final settings = await TrailerSettings.read(services.preferences);
    trailer = await findTrailer(
      services,
      item,
      language: language,
      internet: settings.internet,
    ).timeout(_trailerTimeout, onTimeout: () => null);
  } finally {
    _trailerLookups.remove(item.id);
    searching?.close();
  }
  if (!context.mounted) return;
  // UI-054: an online video without a web view here is no trailer.
  if (trailer == null ||
      !trailerPlayableHere(trailer, TrailerPlatform.instance)) {
    messenger?.showSnackBar(SnackBar(content: Text(l.libraryMenuNoTrailer)));
    return;
  }
  await openTrailerFullScreen(context, item, trailer, language: language);
}

/// The stars [labels] keep for [item], null when none or unreadable.
Future<int?> _rating(LibraryLabels labels, LibraryItem item) async {
  try {
    return await labels.itemRating(item.id);
  } catch (e) {
    debugPrint('Rating of ${item.id} not read: $e');
    return null;
  }
}

/// «Оценить»: 1–5 stars or none, saved for the profile (LIB-022) and sent
/// to Trakt when signed in (SYNC-011).
Future<void> _rate(
  BuildContext context,
  LibraryLabels labels,
  LibraryItem item,
  int? current,
) async {
  final l = context.l10n;
  final services = Services.read(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final picked = await showKDialog<int>(
    context: context,
    builder: (_) => RateDialog(title: item.title, current: current),
  );
  // 0: «Убрать оценку».
  if (picked == null || (picked == 0 && current == null)) return;
  final stars = picked == 0 ? null : picked;
  if (stars == current) return;
  try {
    await labels.setItemRating(item.id, stars);
  } catch (e) {
    debugPrint('Rating of ${item.id} not saved: $e');
    messenger?.showSnackBar(SnackBar(content: Text(l.detailActionFailed)));
    return;
  }
  Haptics.play(HapticEvent.success);
  await services.tellServers(() async {
    final trakt = services.trakt;
    if (trakt?.account.value == null) return;
    try {
      await trakt!.setRating(item.id, stars);
    } catch (e) {
      debugPrint('Trakt rating of ${item.id} not sent: $e');
    }
  });
}

/// The 1–5 stars of «Оценить»: pops the stars picked, 0 for «Убрать
/// оценку», null when closed.
class RateDialog extends StatelessWidget {
  const RateDialog({super.key, required this.title, this.current});

  final String title;
  final int? current;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final accent = Theme.of(context).colorScheme.primary;
    return KWindow(
      key: const ValueKey('rate-dialog'),
      title: title,
      actions: [
        KButton(
          key: const ValueKey('rate-cancel'),
          label: l.commonCancel,
          onPressed: () => Navigator.pop(context),
        ),
        if (current != null)
          KButton(
            key: const ValueKey('rate-clear'),
            label: l.libraryRateClear,
            onPressed: () => Navigator.pop(context, 0),
          ),
      ],
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (var n = 1; n <= 5; n++)
            IconButton(
              key: ValueKey('rate-star-$n'),
              // The remote starts on the current stars, else the first.
              autofocus: n == (current ?? 1),
              iconSize: 36,
              tooltip: l.libraryRateStar(n),
              isSelected: n <= (current ?? 0),
              color: accent,
              icon: const Icon(Icons.star_border_rounded),
              selectedIcon: const Icon(Icons.star_rounded),
              onPressed: () {
                Haptics.play(HapticEvent.selection);
                Navigator.pop(context, n);
              },
            ),
        ],
      ),
    );
  }
}

/// «Информация о файле»: the probe data of [item]'s file in a sheet, the
/// same rows as the page's «Technical info».
Future<void> _showFileInfo(
  BuildContext context,
  LibraryDetails details,
  LibraryItem item,
) async {
  TechInfo? tech;
  try {
    tech = (await details.details(item.id)).tech;
  } catch (e) {
    debugPrint('File info of ${item.id} not read: $e');
  }
  if (!context.mounted) return;
  await showKSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        key: const ValueKey('item-file-info'),
        // The section stands on the page's insets itself.
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(
                left: KDensity.of(context).pageInsets.left,
                right: KDensity.of(context).pageInsets.right,
              ),
              child: Text(
                context.l10n.libraryMenuFileInfo,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: 12),
            TechInfoSection(
              item: item,
              tech: tech,
              notProbedHint: tech == null,
            ),
          ],
        ),
      ),
    ),
  );
}

/// «Скрыть из «Продолжить просмотр»»: Home leaves [item] out until it is
/// played again; «Отменить» puts it back.
Future<void> _hideFromContinue(
  BuildContext context,
  ContinueHidden hidden,
  LibraryItem item,
  DateTime at,
) async {
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final before = await hidden.hide(item, at);
  final undone = await showUndoSnack(
    messenger,
    message: l.libraryContinueHidden,
    undoLabel: l.commonUndo,
  );
  if (undone) await hidden.restore(item, before);
}

/// UI-049 from an episode's menu: its season ([season]) or every episode
/// before it (regular ones for a regular episode, specials for a special)
/// marked watched at once, with «Отменить».
Future<void> _markEpisodes(
  BuildContext context,
  Library library,
  LibraryItem episode, {
  required bool season,
}) async {
  final showId = episode.showId;
  if (showId == null) return;
  final List<LibraryItem> all;
  try {
    all = await library.episodes(showId).first;
  } catch (e) {
    debugPrint('Episodes of $showId not read: $e');
    return;
  }
  final special = (episode.season ?? 1) < 1;
  final targets = <LibraryItem>[];
  if (season) {
    targets.addAll(all.where((e) => e.season == episode.season));
  } else {
    var found = false;
    for (final e in all) {
      if (e.id == episode.id) {
        found = true;
        break;
      }
      if (((e.season ?? 1) < 1) == special) targets.add(e);
    }
    if (!found) return;
  }
  final open = <LibraryItem>[];
  for (final e in targets) {
    final p = await library.progress(e.id);
    if (p?.watched != true) open.add(e);
  }
  if (open.isEmpty || !context.mounted) return;
  await setEpisodesWatched(context, open, watched: true);
}

/// Items whose trailer is being looked up (UI-063).
final _trailerLookups = <String>{};

/// How long «Trailer» waits for a lookup before saying there is none.
const _trailerTimeout = Duration(seconds: 15);

/// «Details» and the lifted preview: the page of [item]; an episode's opens
/// its show at its season (its show read when the row did not carry it).
Future<void> _openDetails(
  BuildContext context,
  Library library,
  LibraryItem item,
  LibraryItem? show,
) async {
  var target = show;
  if (item.kind == ItemKind.episode && target == null && item.showId != null) {
    try {
      target = await library.item(item.showId!);
    } catch (e) {
      debugPrint('Show of ${item.id} not read: $e');
    }
  }
  if (context.mounted) openItem(context, item, show: target);
}

/// «Go to show» of an episode: the page of its show.
Future<void> _openShow(
  BuildContext context,
  Library library,
  LibraryItem episode,
  LibraryItem? show,
) async {
  var target = show;
  if (target == null && episode.showId != null) {
    try {
      target = await library.item(episode.showId!);
    } catch (e) {
      debugPrint('Show of ${episode.id} not read: $e');
    }
  }
  if (target != null && context.mounted) openItem(context, target);
}

/// What the preview of a menu shows besides the art.
typedef _Peek = ({double? progress, LibraryItem? resume});

/// The network episodes of [show] that are not on this device yet.
Future<(List<String>, OfflineDownload?)> _episodesToDownload(
  Library library,
  OfflineController offline,
  LibraryItem show,
) async {
  final ids = <String>[];
  OfflineDownload? active;
  try {
    for (final e in await library.episodes(show.id).first) {
      if (!offlineCapable(e)) continue;
      final d = offline.stateOf(e.id);
      if (d != null && d.state.isActive) {
        active ??= d;
      } else if (d?.state != OfflineState.done) {
        ids.add(e.id);
      }
    }
  } catch (e) {
    debugPrint('Episodes of ${show.id} not read: $e');
    return (const <String>[], null);
  }
  return (ids, active);
}

Future<_Peek> _peek(Library library, LibraryItem item, ItemBadge? badge) async {
  try {
    if (item.kind == ItemKind.show) {
      final next = await resumePoint(library, item);
      return (progress: next?.$2.fraction, resume: next?.$1);
    }
    final known = badge?.progress;
    if (known != null) return (progress: known, resume: null);
    final p = await library.progress(item.id);
    if (p == null || p.watched || p.durationMs <= 0 || p.positionMs <= 0) {
      return (progress: null, resume: null);
    }
    return (progress: p.positionMs / p.durationMs, resume: null);
  } catch (e) {
    debugPrint('Menu preview of ${item.id} not read: $e');
    return (progress: null, resume: null);
  }
}

/// Where [playLibraryItem] goes on: the film itself or the episode of a show
/// in progress. Null when it starts from the beginning.
Future<(LibraryItem, Progress)?> resumePoint(
  Library library,
  LibraryItem item,
) async {
  if (item.kind != ItemKind.show) {
    final p = await library.progress(item.id);
    return p == null || resumePositionMs(p) <= 0 ? null : (item, p);
  }
  for (final (i, p) in await library.continueWatching().first) {
    if (i.showId == item.id) return (i, p);
  }
  return null;
}

Future<bool> _inTraktWatchlist(TraktLink trakt, LibraryItem item) async {
  try {
    return await trakt.inWatchlist(item.id);
  } catch (e) {
    debugPrint('Trakt watchlist of ${item.id} not read: $e');
    return false;
  }
}

Future<void> _setTraktWatchlist(
  BuildContext context,
  TraktLink? trakt,
  LibraryItem item,
  bool listed,
) async {
  if (trakt == null) return;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  var ok = false;
  try {
    ok = await trakt.setWatchlisted(item.id, listed);
  } catch (e) {
    debugPrint('Trakt watchlist of ${item.id} not changed: $e');
  }
  messenger?.showSnackBar(
    SnackBar(
      content: Text(
        !ok
            ? l.traktWatchlistFailed
            : listed
            ? l.traktWatchlistAdded
            : l.traktWatchlistRemoved,
      ),
    ),
  );
}

Future<bool> _isFavorite(LibraryLists? lists, LibraryItem item) async {
  if (lists == null) return false;
  try {
    return await lists.isFavorite(item.id);
  } catch (_) {
    return false;
  }
}

IconData _icon(
  LibraryItemAction a, {
  bool favorite = false,
  bool listed = false,
}) => switch (a) {
  LibraryItemAction.play => Icons.play_arrow_rounded,
  LibraryItemAction.markWatched => Icons.check_circle_outline,
  LibraryItemAction.markUnwatched => Icons.remove_done,
  LibraryItemAction.favorite =>
    favorite ? Icons.favorite : Icons.favorite_border,
  LibraryItemAction.playlist => Icons.playlist_add,
  LibraryItemAction.editMetadata => Icons.edit_outlined,
  LibraryItemAction.download => Icons.download_outlined,
  LibraryItemAction.personal => Icons.folder_special_outlined,
  LibraryItemAction.traktWatchlist =>
    listed ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined,
  LibraryItemAction.details => Icons.info_outline_rounded,
  LibraryItemAction.copyLink => Icons.link_rounded,
  LibraryItemAction.deleteDownload => Icons.delete_outline_rounded,
  LibraryItemAction.deleteMedia => Icons.delete_forever_outlined,
  LibraryItemAction.trailer => Icons.movie_outlined,
  LibraryItemAction.share => Icons.ios_share_rounded,
  LibraryItemAction.goToShow => Icons.tv_rounded,
  LibraryItemAction.rate => Icons.star_border_rounded,
  LibraryItemAction.fileInfo => Icons.description_outlined,
  LibraryItemAction.hideContinue => Icons.visibility_off_outlined,
  LibraryItemAction.markPrevious => Icons.done_all,
  LibraryItemAction.markSeason => Icons.playlist_add_check_rounded,
  LibraryItemAction.playlistRemove => Icons.playlist_remove_rounded,
  LibraryItemAction.playlistUp => Icons.arrow_upward_rounded,
  LibraryItemAction.playlistDown => Icons.arrow_downward_rounded,
  LibraryItemAction.notInterested => Icons.not_interested_rounded,
  LibraryItemAction.lessLikeThis => Icons.thumb_down_outlined,
  LibraryItemAction.more => Icons.more_horiz_rounded,
};

String _label(
  AppLocalizations l,
  LibraryItemAction a, {
  bool favorite = false,
  bool listed = false,
  bool started = false,
  int? rating,
}) => switch (a) {
  LibraryItemAction.more => l.detailMenuMore,
  LibraryItemAction.play => started ? l.libraryMenuResume : l.commonPlay,
  LibraryItemAction.markWatched => l.libraryMenuMarkWatched,
  LibraryItemAction.markUnwatched => l.libraryMenuMarkUnwatched,
  LibraryItemAction.favorite =>
    favorite ? l.libraryMenuUnfavorite : l.libraryMenuFavorite,
  LibraryItemAction.playlist => l.libraryMenuPlaylist,
  LibraryItemAction.editMetadata => l.commonFixMatch,
  LibraryItemAction.download => l.libraryMenuDownload,
  LibraryItemAction.personal => l.personalMoveTo,
  LibraryItemAction.traktWatchlist =>
    listed ? l.traktWatchlistRemove : l.traktWatchlistAdd,
  LibraryItemAction.details => l.libraryMenuDetails,
  LibraryItemAction.copyLink => l.libraryMenuCopyLink,
  LibraryItemAction.deleteDownload => l.offlineActionDelete,
  LibraryItemAction.deleteMedia => l.libraryDeleteAction,
  LibraryItemAction.trailer => l.libraryMenuTrailer,
  LibraryItemAction.share => l.libraryMenuShare,
  LibraryItemAction.goToShow => l.libraryMenuGoToShow,
  LibraryItemAction.rate =>
    rating == null ? l.libraryMenuRate : l.libraryMenuRated(rating),
  LibraryItemAction.fileInfo => l.libraryMenuFileInfo,
  LibraryItemAction.hideContinue => l.libraryMenuHideContinue,
  LibraryItemAction.markPrevious => l.showMarkPreviousWatched,
  LibraryItemAction.markSeason => l.showMarkSeasonWatched,
  LibraryItemAction.playlistRemove => l.musicPlaylistRemoveTrack,
  LibraryItemAction.playlistUp => l.libraryPlaylistMoveUp,
  LibraryItemAction.playlistDown => l.libraryPlaylistMoveDown,
  LibraryItemAction.notInterested => l.forYouNotInterested,
  LibraryItemAction.lessLikeThis => l.forYouLessLikeThis,
};

/// Plays a movie from its saved position; a show from the episode its page
/// goes on with ([showContinueTarget], BUG-629: a special is never the
/// first). [wanted] and [clear]: as in [playVideo].
Future<void> playLibraryItem(
  BuildContext context,
  LibraryItem item, {
  bool Function()? wanted,
  Future<bool> Function()? clear,
}) async {
  final library = Services.read(context).library;
  var plays = item;
  var start = 0;
  if (item.kind == ItemKind.show) {
    final next = showContinueTarget(
      (await episodesOf(library, item.id)).episodes,
    );
    if (next == null) return;
    plays = next.episode.item;
    if (next.resume) start = resumePositionMs(next.episode.progress);
  } else {
    start = resumePositionMs(await library.progress(item.id));
  }
  if (!context.mounted) return;
  await playVideo(
    context,
    plays,
    startPositionMs: start,
    wanted: wanted,
    clear: clear,
  );
}

/// Marks a movie (or every episode of a show) as watched, on the servers of
/// [services] too.
Future<void> markWatched(
  Library library,
  LibraryItem item, {
  AppServices? services,
}) async {
  final targets = item.kind == ItemKind.show
      ? await library.episodes(item.id).first
      : [item];
  // All of a show at once: a failure leaves none of it marked.
  if (item.kind == ItemKind.show) {
    if (watchMarksOf(library) case final marks?) {
      await marks.setWatchedMany([
        for (final t in targets) t.id,
      ], watched: true);
      for (final t in targets) {
        await _tellWatched(services, t.id, true);
      }
      return;
    }
  }
  final now = DateTime.now();
  for (final t in targets) {
    final d = t.durationMs ?? 0;
    await library.saveProgress(
      Progress(
        itemId: t.id,
        positionMs: d,
        durationMs: d,
        updatedAt: now,
        watched: true,
      ),
    );
    await _tellWatched(services, t.id, true);
  }
}

Future<void> _tellWatched(AppServices? services, String id, bool watched) =>
    services?.tellServers(() async {
      // NET-014: a Jellyfin item is marked at the server too.
      try {
        await services.jellyfin?.setWatched(id, watched);
      } catch (e) {
        debugPrint('Jellyfin watched mark of $id not sent: $e');
      }
      // SYNC-011: and on Trakt, when signed in; it forgets the plays too.
      try {
        await services.trakt?.setWatched(id, watched);
      } catch (e) {
        debugPrint('Trakt watched mark of $id not sent: $e');
      }
    }) ??
    Future.value();

/// Clears the watched mark of a movie (or of every episode of a show),
/// QA-015.
Future<void> markUnwatched(
  Library library,
  LibraryWatchMarks marks,
  LibraryItem item, {
  AppServices? services,
}) async {
  final targets = item.kind == ItemKind.show
      ? await library.episodes(item.id).first
      : [item];
  if (item.kind == ItemKind.show) {
    await marks.setWatchedMany([for (final t in targets) t.id], watched: false);
  } else {
    await marks.markUnwatched(item.id);
  }
  for (final t in targets) {
    await _tellWatched(services, t.id, false);
  }
}
