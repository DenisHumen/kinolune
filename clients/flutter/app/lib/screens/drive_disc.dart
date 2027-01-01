// SPDX-License-Identifier: MPL-2.0
//
// PLAY-020, UI-048: the disc in a drive. Its banner when it is put in
// ([DriveDiscNotices]), its row on Home and among the sources while it is in
// ([DriveDiscRows]), and its film in the usual player ([playDriveDisc]). Taken
// out, the disc takes its row, its banner and its player with it.
//
// Only unprotected discs play. A protected one is said to be so, and that is
// all: nothing here offers or names a way round the protection (ADR-0139).

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../library/drive_discs.dart';
import '../notices/in_app_notices.dart';
import '../profiles/grown_ups_only.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart' show KButton;
import '../widgets/format.dart' show formatTimecode;
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/thing_row.dart';
import 'outside_library.dart';
import 'playback.dart' show ProgressWriter, discChapters;

/// How long the banner of a disc waits: who put it in is on the way back to
/// the sofa.
const discNoticeStays = Duration(seconds: 20);

/// The film of [d] when [discs] know it, else what the disc calls itself.
String driveDiscTitle(AppLocalizations l, DriveDisc d, DriveDiscs discs) {
  final name = discs.filmOf(d)?.title ?? discName(d.name);
  return name.isEmpty ? l.driveDiscUntitled : name;
}

/// What the video [file] of a disc with ordinary files is called: its name,
/// with its folders when the videos lie in several.
String discFileName(DriveDisc d, DiscTitle file) {
  String folder(DiscTitle t) =>
      t.id.contains('/') ? t.id.substring(0, t.id.lastIndexOf('/')) : '';
  final one = {for (final f in d.files) folder(f)}.length < 2;
  final name = one ? file.id.split('/').last : file.id.replaceAll('/', ' / ');
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

String _kind(AppLocalizations l, DriveDisc d) => switch (d.kind) {
  DriveDiscKind.bluRay when d.film?.uhd ?? false => 'Ultra HD Blu-ray',
  DriveDiscKind.bluRay => 'Blu-ray',
  DriveDiscKind.dvd => 'DVD',
  DriveDiscKind.audioCd => l.driveDiscAudioCd,
  DriveDiscKind.files => l.driveDiscFiles,
};

String _place(AppServices services, AppLocalizations l, DriveDisc d) {
  final id = d.sourceId;
  if (id == null) return l.driveDiscHere;
  final name = services.managedSource(id)?.name ?? '';
  return name.isEmpty ? l.driveDiscServerUnnamed : l.driveDiscServer(name);
}

/// Why there is nothing to watch on [d]; null: there is.
String? driveDiscTrouble(AppLocalizations l, DriveDisc d) => d.film != null
    ? null
    : d.protection != null
    ? l.driveDiscProtected
    : d.kind == DriveDiscKind.audioCd
    ? l.driveDiscAudio
    : l.driveDiscNothing;

/// Tells about discs through the notices of the app (UI-026).
class DriveDiscNotices {
  DriveDiscNotices(this.services, {required this.post});

  final AppServices services;
  final void Function(InAppNotice notice) post;
  final _subs = <StreamSubscription<DriveDisc>>[];

  static String _id(DriveDisc d) => 'disc-${d.id}';

  void start() {
    final discs = services.driveDiscs;
    _subs
      ..add(discs.found.listen(_found))
      ..add(discs.gone.listen((d) => services.notices.remove(_id(d))));
    unawaited(discs.tell());
  }

  void _found(DriveDisc d) {
    if (services.profileControl.restricted) return;
    final plays = d.film != null;
    final resume = services.driveDiscs.resumeMs(d);
    post(
      InAppNotice(
        id: _id(d),
        kind: InAppNoticeKind.disc,
        title: (l) => d.name.isEmpty
            ? l.driveDiscFound
            : l.driveDiscFoundNamed(driveDiscTitle(l, d, services.driveDiscs)),
        body: (l) =>
            driveDiscTrouble(l, d) ??
            '${_kind(l, d)} · ${_place(services, l, d)}',
        actionLabel: !plays
            ? null
            : resume > 0
            ? (l) => l.detailResumeAt(formatTimecode(resume))
            : (l) => l.noticeWatch,
        onAction: !plays
            ? null
            : d.files.length > 1
            ? (context) => showDriveDisc(context, d)
            : (context) => playDriveDisc(context, d),
        dismissLabel: (l) => plays ? l.driveDiscNotNow : l.libraryUnplayableOk,
        duration: discNoticeStays,
      ),
    );
  }

  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
  }
}

/// Plays the film of [disc] with all its tracks, chapters and angles, from
/// where it was left; or its [extra], which remembers nothing unless it is an
/// ordinary file. Ends when the disc is taken out.
Future<void> playDriveDisc(
  BuildContext context,
  DriveDisc disc, {
  bool fromStart = false,
  DiscTitle? extra,
}) async {
  final services = Services.read(context);
  final discs = services.driveDiscs;
  final l = context.l10n;
  final title = extra ?? disc.film;
  if (title == null || title.angleUris.isEmpty) {
    return showDriveDisc(context, disc);
  }
  if (!discs.isIn(disc.id)) return _tellGone(services, null);
  final isFile = disc.kind == DriveDiscKind.files;
  final remembers = extra == null || isFile;
  final placeId = disc.placeOf(title);
  final start = !remembers || fromStart
      ? 0
      : await discs.freshResumeMs(placeId);
  final relayed = disc.sourceId != null && await discs.throughRelay(disc);
  if (!context.mounted) return;
  // Taken out while the server was asked.
  if (!discs.isIn(disc.id)) return _tellGone(services, null);
  if (relayed) {
    return _say(
      context,
      driveDiscTitle(l, disc, discs),
      l.driveDiscThroughRelay,
    );
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final guest = services.watchesAsGuest;
  Route<void>? route;
  var place = 0;
  var takenOut = false;
  final gone = discs.gone.listen((d) {
    if (d.id != disc.id) return;
    takenOut = true;
    _tellGone(services, guest || !remembers || place <= 0 ? null : place);
    final r = route;
    if (r == null || !r.isActive) return;
    // Its panels over it go first.
    navigator
      ..popUntil((top) => top == r)
      ..pop();
  });
  final writer = ProgressWriter(discs.savePlace);
  final angles = title.angleUris;
  try {
    await playOutsideLibrary(
      context,
      PlayRequest(
        uri: angles.first,
        title: isFile
            ? discFileName(disc, title)
            : driveDiscTitle(l, disc, discs),
        startPositionMs: start,
        durationMs: title.durationMs,
        chapters: title.chaptersMs.length < 2 ? null : discChapters(title),
        angles: angles.length > 1 ? angles : const [],
        streamLanguages: {
          for (final s in title.streams)
            if (s.language.isNotEmpty) s.id: s.language,
        },
      ),
      onProgress: (position, duration) {
        place = position;
        if (guest || !remembers || takenOut) return;
        writer.add(
          Progress(
            itemId: placeId,
            positionMs: position,
            durationMs: duration > 0 ? duration : title.durationMs,
            updatedAt: DateTime.now(),
          ),
        );
      },
      route: (builder) => route = MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: builder,
      ),
    );
  } finally {
    await gone.cancel();
  }
  await discs.placesChanged();
}

/// The player closed by itself: why, and that nothing is lost.
void _tellGone(AppServices services, int? place) => services.notifier.post(
  InAppNotice(
    id: 'disc-gone',
    kind: InAppNoticeKind.disc,
    title: (l) => l.driveDiscGone,
    body: place == null
        ? null
        : (l) => l.driveDiscGoneBody(formatTimecode(place)),
    dismissLabel: (l) => l.libraryUnplayableOk,
  ),
);

Future<void> _say(BuildContext context, String title, String text) =>
    showKDialog<void>(
      context: context,
      builder: (context) => KWindow(
        key: const ValueKey('drive-disc-window'),
        title: title,
        message: text,
        actions: [
          KButton(
            label: context.l10n.libraryUnplayableOk,
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
    );

/// What can be done with [disc]: go on, from the beginning, its extras. A disc
/// with nothing but its film plays at once.
Future<void> showDriveDisc(BuildContext context, DriveDisc disc) async {
  final services = Services.read(context);
  final l = context.l10n;
  final name = driveDiscTitle(l, disc, services.driveDiscs);
  if (driveDiscTrouble(l, disc) case final trouble?) {
    return _say(context, name, trouble);
  }
  if (disc.files.length > 1) return _showFiles(context, disc, name);
  final extras = [
    for (final e in disc.playback!.extras)
      if (e.angleUris.isNotEmpty) e,
  ];
  final resume = services.driveDiscs.resumeMs(disc);
  if (extras.isEmpty && resume == 0) return playDriveDisc(context, disc);
  final chosen = await showKDialog<({bool fromStart, DiscTitle? extra})>(
    context: context,
    builder: (context) {
      final l = context.l10n;
      KChoiceTile tile(
        String key,
        String label, {
        bool first = false,
        bool fromStart = false,
        DiscTitle? extra,
      }) => KChoiceTile(
        key: ValueKey('drive-disc-$key'),
        plate: true,
        autofocus: first,
        selected: false,
        title: Text(label),
        onTap: () =>
            Navigator.pop(context, (fromStart: fromStart, extra: extra)),
      );
      return KWindow(
        key: const ValueKey('drive-disc-window'),
        title: name,
        message: '${_kind(l, disc)} · ${_place(services, l, disc)}',
        actions: [
          KButton(
            label: l.commonCancel,
            onPressed: () => Navigator.pop(context),
          ),
        ],
        child: Column(
          children: [
            if (resume > 0)
              tile(
                'resume',
                l.detailResumeAt(formatTimecode(resume)),
                first: true,
              ),
            tile(
              'start',
              resume > 0 ? l.driveDiscFromStart : l.noticeWatch,
              fromStart: true,
              first: resume == 0,
            ),
            for (final (i, e) in extras.indexed)
              tile(
                'extra-$i',
                l.driveDiscExtra(i + 1, formatTimecode(e.durationMs)),
                extra: e,
              ),
          ],
        ),
      );
    },
  );
  if (chosen == null || !context.mounted) return;
  await playDriveDisc(
    context,
    disc,
    fromStart: chosen.fromStart,
    extra: chosen.extra,
  );
}

/// The videos of a disc with ordinary files: a press plays one, from where it
/// was left.
Future<void> _showFiles(
  BuildContext context,
  DriveDisc disc,
  String name,
) async {
  final services = Services.read(context);
  final discs = services.driveDiscs;
  final files = disc.files;
  await Future.wait([
    for (final f in files) discs.freshResumeMs(disc.placeOf(f)),
  ]);
  if (!context.mounted) return;
  // The one left half-way is the one to go on with.
  final left = files.indexWhere((f) => discs.resumeAt(disc.placeOf(f)) > 0);
  final chosen = await showKDialog<DiscTitle>(
    context: context,
    builder: (context) {
      final l = context.l10n;
      return KWindow(
        key: const ValueKey('drive-disc-window'),
        title: name,
        message: '${_kind(l, disc)} · ${_place(services, l, disc)}',
        actions: [
          KButton(
            label: l.commonCancel,
            onPressed: () => Navigator.pop(context),
          ),
        ],
        child: Column(
          children: [
            for (final (i, f) in files.indexed)
              KChoiceTile(
                key: ValueKey('drive-disc-file-$i'),
                plate: true,
                autofocus: i == (left < 0 ? 0 : left),
                selected: false,
                title: Text(
                  [
                    discFileName(disc, f),
                    if (discs.resumeAt(disc.placeOf(f)) case final at
                        when at > 0)
                      l.detailResumeAt(formatTimecode(at)),
                  ].join(' · '),
                ),
                onTap: () => Navigator.pop(context, f),
              ),
          ],
        ),
      );
    },
  );
  if (chosen == null || !context.mounted) return;
  await playDriveDisc(context, disc, extra: chosen);
}

/// The discs in the drives as rows; nothing without one.
class DriveDiscRows extends StatelessWidget {
  const DriveDiscRows({super.key, this.margin = EdgeInsets.zero});

  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    return GrownUpsOnly(
      child: ListenableBuilder(
        listenable: services.driveDiscs,
        builder: (context, _) {
          final l = context.l10n;
          final discs = services.driveDiscs.discs;
          if (discs.isEmpty) return const SizedBox.shrink();
          return Padding(
            padding: margin,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final d in discs)
                  ThingRow(
                    key: ValueKey('drive-disc-${d.id}'),
                    picture: ThingPicture(
                      icon: Icons.album_outlined,
                      url: services.driveDiscs.filmOf(d)?.posterUrl,
                      aspect: services.driveDiscs.filmOf(d)?.posterUrl == null
                          ? 1
                          : 2 / 3,
                    ),
                    title: driveDiscTitle(l, d, services.driveDiscs),
                    detail: [
                      _kind(l, d),
                      _place(services, l, d),
                      ?driveDiscTrouble(l, d),
                      if (services.driveDiscs.resumeMs(d) case final at
                          when at > 0)
                        l.detailResumeAt(formatTimecode(at)),
                    ].join(' · '),
                    trailing: d.film == null
                        ? null
                        : Icon(
                            Icons.play_arrow_rounded,
                            color: RowInk.of(context) ?? KColors.textSecondary,
                          ),
                    onTap: () => unawaited(showDriveDisc(context, d)),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
