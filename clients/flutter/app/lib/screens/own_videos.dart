// SPDX-License-Identifier: MPL-2.0
//
// «Мои видео» (LIB-025, ADR-0099): footage from phones and cameras the core
// found among the user's files. They are never recognized and never sent
// to a provider; they are neither hidden nor locked («Личное» is where the
// user moves things, UI-034). Home shows them in a row ([OwnVideosRow]),
// «Все» opens the whole list ([OwnVideosScreen]); a tap plays the file.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../profiles/grown_ups_only.dart';
import '../services/app_services.dart';
import '../start/first_frame.dart';
import '../theme/kinolune_theme.dart';
import 'sources_screen.dart';
import '../widgets/focusable.dart';
import '../widgets/artwork.dart';
import '../widgets/cards.dart';
import '../widgets/format.dart';
import '../widgets/video_frame_image.dart';
import '../personal/personal_screen.dart' show moveFolderToPersonal;
import 'outside_library.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/waiting.dart';
import '../widgets/work_page.dart';

/// The content kinds of the app's library, if it has them (the Rust core).
LibraryContentKinds? contentKindsOf(BuildContext context) =>
    switch (Services.of(context).library) {
      final LibraryContentKinds k => k,
      _ => null,
    };

/// A name the camera gave: the day and the time it was shot and no word of
/// the user (`VID_20240612_183000`, `2024-06-12 18.30.00`).
final _cameraName = RegExp(
  r'^[a-z]*[-_ ]?(19|20)\d\d[-_.]?\d\d[-_.]?\d\d([-_ .~()t\d]|at|wa)*$',
  caseSensitive: false,
);

/// BUG-660: the day it was shot instead of a name only a camera can read.
String ownVideoTitle(BuildContext context, OwnVideo v) =>
    _cameraName.hasMatch(v.title)
    ? DateFormat.yMMMMd(Localizations.localeOf(context).toLanguageTag())
          .format(v.takenAt)
    : v.title;

/// «12 июн. 2024 · 3 мин»: when it was shot and how long it is. Under a
/// title that is the day, the time of it: «18:30 · 3 мин».
String ownVideoSubtitle(BuildContext context, OwnVideo v) {
  final l = context.l10n;
  final locale = Localizations.localeOf(context).toLanguageTag();
  final at = v.takenAt;
  return [
    if (!_cameraName.hasMatch(v.title))
      DateFormat.yMMMd(locale).format(at)
    // Noon sharp: the name has the day only.
    else if (at.hour != 12 || at.minute != 0 || at.second != 0)
      TimeOfDay.fromDateTime(at).format(context),
    formatRuntime(l, v.durationMs),
  ].where((s) => s.isNotEmpty).join(' · ');
}

/// UI-032: the frame of [video] from the file itself over the
/// placeholder.
Widget ownVideoArt(LibraryContentKinds kinds, OwnVideo video) =>
    VideoFrameImage(
      key: ValueKey('own-video-frame-box-${video.fileId}'),
      load: () => kinds.ownVideoFrame(video),
      imageKey: ValueKey('own-video-frame-${video.fileId}'),
      fallback: Artwork(
        url: null,
        seed: 'own:${video.fileId}',
        style: ArtStyle.backdrop,
      ),
    );

/// Plays [video]; a snackbar if it cannot be played here.
Future<void> playOwnVideo(
  BuildContext context,
  LibraryContentKinds kinds,
  OwnVideo video,
) async {
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final title = ownVideoTitle(context, video);
  final playing = OutsideVideo(context);
  final uris = await kinds.ownVideoPlayUris(video).onError((Object e, st) {
    playing.ended(played: false);
    return Error.throwWithStackTrace(e, st);
  });
  if (uris.isEmpty) {
    messenger?.showSnackBar(SnackBar(content: Text(l.browserCannotPlay)));
    return playing.ended(played: false);
  }
  if (!context.mounted) return playing.ended(played: false);
  await playOutsideLibrary(
    context,
    PlayRequest(uri: uris.first, title: title, durationMs: video.durationMs),
    video: playing,
  );
}

/// «Мои видео» of [kinds], reloaded when the library changes.
class _OwnVideosLoader extends StatefulWidget {
  const _OwnVideosLoader({required this.kinds, required this.builder});

  final LibraryContentKinds kinds;
  final Widget Function(BuildContext context, List<OwnVideo>? videos) builder;

  @override
  State<_OwnVideosLoader> createState() => _OwnVideosLoaderState();
}

class _OwnVideosLoaderState extends State<_OwnVideosLoader>
    with FirstFramePart {
  List<OwnVideo>? _videos;
  StreamSubscription<void>? _sub;
  StreamSubscription<void>? _personalSub;
  Object? _personal;

  @override
  void initState() {
    super.initState();
    _sub = widget.kinds.contentKindChanges.listen((_) => _load());
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A clip moved to «Личное» leaves the list.
    final personal = Services.of(context).personal;
    if (!identical(personal, _personal)) {
      _personal = personal;
      _personalSub?.cancel();
      _personalSub = personal?.changes.listen((_) => _load());
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _personalSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final v = await widget.kinds.ownVideos();
      if (mounted) setState(() => _videos = v);
    } catch (_) {
      // The library closed meanwhile: keep what is shown.
    }
    partRead();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _videos);
}

/// The folder of [video] relative to its source root ('' at the root).
String _folderOf(OwnVideo video) {
  final i = video.relPath.lastIndexOf('/');
  return i <= 0 ? '' : video.relPath.substring(0, i);
}

/// Long press, right click, the menu key or a held OK on a clip: «Скрыть в
/// Личное» moves the clip's folder to a personal library (a folder at the
/// source root only, never the whole source).
Future<void> _ownVideoMenu(BuildContext context, OwnVideo video) async {
  final folder = _folderOf(video);
  if (folder.isEmpty || Services.read(context).personal == null) return;
  final l = context.l10n;
  final hide = await showKForm<bool>(
    context: context,
    maxWidth: 440,
    builder: (context) => FormWindow(
      title: ownVideoTitle(context, video),
      padded: false,
      children: [
        ThingRow(
          key: const ValueKey('own-video-to-personal'),
          picture: const ThingPicture(icon: Icons.lock_outline_rounded),
          title: l.homeOwnVideosToPersonal,
          detail: folder,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
    ),
  );
  if (hide == true && context.mounted) {
    await moveFolderToPersonal(context, '${video.sourceId}', folder);
  }
}

/// Home when the library has nothing but the user's own clips: the
/// «Мои видео» row instead of the empty state.
class HomeOwnVideosOrEmpty extends StatelessWidget {
  const HomeOwnVideosOrEmpty({super.key, required this.empty, this.below});

  final Widget empty;

  /// Under the row: the way to add films, as on an empty Home (BUG-661).
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final kinds = contentKindsOf(context);
    if (kinds == null) return empty;
    return _OwnVideosLoader(
      kinds: kinds,
      builder: (context, videos) {
        if (videos == null || videos.isEmpty) return empty;
        final d = KDensity.of(context);
        return ListView(
          key: const ValueKey('home-only-own-videos'),
          padding: EdgeInsets.only(
            top: d.safeTop(context) + 24,
            bottom: d.bottomOf(context) + 24,
          ),
          clipBehavior: Clip.none,
          children: [
            const OwnVideosRow(),
            if (below case final below?)
              Padding(
                padding: d.pageInsets.copyWith(top: 24, bottom: 24),
                child: Center(child: below),
              ),
          ],
        );
      },
    );
  }
}

/// The «Мои видео» row of Home; nothing while there are none.
class OwnVideosRow extends StatelessWidget {
  const OwnVideosRow({super.key});

  @override
  Widget build(BuildContext context) {
    final kinds = contentKindsOf(context);
    if (kinds == null) return const SizedBox.shrink();
    return _OwnVideosLoader(
      kinds: kinds,
      builder: (context, videos) {
        if (videos == null || videos.isEmpty) return const SizedBox.shrink();
        final d = KDensity.of(context);
        final l = context.l10n;
        return Padding(
          padding: EdgeInsets.only(bottom: d.rowGap),
          child: MediaRow(
            key: const ValueKey('home-own-videos'),
            title: l.homeOwnVideosTitle,
            itemCount: videos.length,
            height:
                d.landscapeWidth * 9 / 16 +
                cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
                (d.isTv ? 12 : 6),
            onSeeAll: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const OwnVideosScreen()),
            ),
            // QA-015: TV has no header link, and «Мои видео» no section.
            seeAllTileWidth: d.landscapeWidth,
            total: videos.length,
            itemBuilder: (context, i) {
              final v = videos[i];
              return LandscapeCard(
                key: ValueKey('own-video-${v.fileId}'),
                width: d.landscapeWidth,
                seed: 'own:${v.fileId}',
                art: ownVideoArt(kinds, v),
                title: ownVideoTitle(context, v),
                subtitle: ownVideoSubtitle(context, v),
                onTap: () => playOwnVideo(context, kinds, v),
                onContextMenu: (_) => _ownVideoMenu(context, v),
              );
            },
          ),
        );
      },
    );
  }
}

/// All of «Мои видео», newest first.
class OwnVideosScreen extends StatelessWidget {
  const OwnVideosScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final kinds = contentKindsOf(context);
    final d = KDensity.of(context);
    final l = context.l10n;
    return KeyedSubtree(
      key: const ValueKey('own-videos-page'),
      child: kinds == null
          ? WorkPage(title: l.homeOwnVideosTitle, slivers: const [])
          : _OwnVideosLoader(
              kinds: kinds,
              builder: (context, videos) => WorkPage(
                title: l.homeOwnVideosTitle,
                measure: double.infinity,
                scrollKey: const ValueKey('own-videos-grid'),
                slivers: videos == null
                    ? [
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          sliver: WaitingWall(
                            grid: _gridOf(context),
                            aspect: 16 / 9,
                          ),
                        ),
                      ]
                    : videos.isEmpty
                    ? [
                        SliverToBoxAdapter(
                          child: WorkEmpty(
                            icon: Icons.videocam_outlined,
                            title: l.homeOwnVideosEmptyTitle,
                            message: l.homeOwnVideosEmptyMessage,
                            // DSN-028 №4: the one button that fixes it.
                            action: GrownUpsOnly(
                              child: KButton(
                                key: const ValueKey('own-videos-empty-sources'),
                                lens: true,
                                autofocus: d.isTv,
                                icon: Icons.folder_open_outlined,
                                label: l.sourcesManage,
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const SourcesScreen(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ]
                    : [
                        for (final (i, (month, clips)) in _byMonth(
                          context,
                          videos,
                        ).indexed) ...[
                          if (month != null)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.only(
                                  bottom: KDensity.of(context).isTv ? 10 : 0,
                                ),
                                child: RowsHeading(month),
                              ),
                            ),
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                            sliver: _grid(context, kinds, clips, first: i == 0),
                          ),
                        ],
                      ],
              ),
            ),
    );
  }

  /// The clips as a line of time: a heading for each month.
  static List<(String?, List<OwnVideo>)> _byMonth(
    BuildContext context,
    List<OwnVideo> videos,
  ) {
    final months = <(int, int), List<OwnVideo>>{};
    for (final v in videos) {
      (months[(v.takenAt.year, v.takenAt.month)] ??= []).add(v);
    }
    // Months of one clip each would leave the page full of holes.
    if (videos.length < months.length * 2) return [(null, videos)];
    return [
      for (final clips in months.values)
        (monthName(context, clips.first.takenAt), clips),
    ];
  }

  static CardGridDelegate _gridOf(BuildContext context) {
    final d = KDensity.of(context);
    return CardGridDelegate(
      foldGutter: d.foldGutter,
      minItemWidth: d.landscapeWidth,
      mainSpacing: 18,
      crossSpacing: d.gap,
      artAspect: 9 / 16,
      extraHeight:
          cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
          (d.isTv ? 12 : 6),
    );
  }

  Widget _grid(
    BuildContext context,
    LibraryContentKinds kinds,
    List<OwnVideo> videos, {
    required bool first,
  }) {
    final d = KDensity.of(context);
    return SliverGrid.builder(
      gridDelegate: _gridOf(context),
      itemCount: videos.length,
      itemBuilder: (context, i) {
        final v = videos[i];
        return LayoutBuilder(
          builder: (context, c) => LandscapeCard(
            key: ValueKey('own-video-${v.fileId}'),
            width: c.maxWidth,
            seed: 'own:${v.fileId}',
            art: ownVideoArt(kinds, v),
            title: ownVideoTitle(context, v),
            subtitle: ownVideoSubtitle(context, v),
            autofocus: first && i == 0 && d.isTv,
            onTap: () => playOwnVideo(context, kinds, v),
            onContextMenu: (_) => _ownVideoMenu(context, v),
          ),
        );
      },
    );
  }
}
