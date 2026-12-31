// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../integration/library.dart';
import '../l10n/l10n.dart';

String formatRuntime(AppLocalizations l, int? ms) {
  if (ms == null || ms <= 0) return '';
  // A clip of a phone is often shorter than a minute (BUG-516).
  if (ms < 60000) return l.formatSeconds((ms / 1000).ceil());
  final m = (ms / 60000).round();
  if (m < 60) return l.formatMinutes(m);
  return l.formatHoursMinutes(m ~/ 60, m % 60);
}

/// The time of day as the clock of this device shows it: `14:05`, or
/// `2:05 PM` where the system counts by twelve hours and [locale] does too
/// (BUG-480).
String clockTime(String locale, DateTime t) =>
    (WidgetsBinding.instance.platformDispatcher.alwaysUse24HourFormat
            ? DateFormat.Hm(locale)
            : DateFormat.jm(locale))
        .format(t);

/// [clockTime] in the language of the interface.
String clockTimeOf(BuildContext context, DateTime t) =>
    clockTime(Localizations.localeOf(context).toLanguageTag(), t);

String formatClock(int ms) {
  final d = Duration(milliseconds: ms);
  final s = d.inSeconds % 60;
  return '${d.inMinutes}:${s.toString().padLeft(2, '0')}';
}

/// `1:23:45` from an hour on, `41:07` below.
String formatTimecode(int ms) {
  final d = Duration(milliseconds: ms < 0 ? 0 : ms);
  String two(int v) => v.toString().padLeft(2, '0');
  final s = two(d.inSeconds % 60);
  return d.inHours > 0
      ? '${d.inHours}:${two(d.inMinutes % 60)}:$s'
      : '${d.inMinutes}:$s';
}

String formatRemaining(AppLocalizations l, Progress p) {
  final left = ((p.durationMs - p.positionMs) / 60000).round();
  if (left < 1) return l.formatUnderMinuteLeft;
  return left >= 60
      ? l.formatHoursMinutesLeft(left ~/ 60, left % 60)
      : l.formatMinutesLeft(left);
}

/// A span of a show, a season or a movie (UI-056): «40 мин», «7 ч 10 мин»,
/// «12 ч»; from 100 h on only hours. [approx]: «≈» in front (a duration
/// from metadata or unknown).
String formatSpan(AppLocalizations l, int ms, {bool approx = false}) {
  final m = ms <= 0 ? 0 : (ms / 60000).round().clamp(1, 1 << 30);
  final h = m ~/ 60;
  final s = m < 60
      ? l.formatMinutes(m)
      : (h >= 100 || m % 60 == 0)
      ? l.formatHours(h)
      : l.formatHoursMinutes(h, m % 60);
  return approx ? '≈$s' : s;
}

/// The time left of [t] (UI-056): «осталось 4 ч 10 мин», «просмотрено»
/// when every episode is watched; empty when nothing was watched or
/// started yet (the total says it all) or nothing is known to be left.
String formatLeftOf(AppLocalizations l, RuntimeTotal t) {
  if (t.allWatched) return l.formatAllWatched;
  if (t.untouched || t.remainingMs <= 0) return '';
  return l.formatLeft(
    formatSpan(l, t.remainingMs, approx: t.remainingEstimated),
  );
}

/// The runtime of a show (UI-056): «всего 21 ч 40 мин · осталось 12 ч 5 мин»;
/// empty when no duration is known.
String formatShowRuntime(AppLocalizations l, RuntimeTotal t) {
  if (t.totalMs <= 0) return '';
  return [
    l.formatTotal(formatSpan(l, t.totalMs, approx: t.estimated)),
    formatLeftOf(l, t),
  ].where((s) => s.isNotEmpty).join(' · ');
}

/// The line of a season tab (UI-056): «10 серий · 7 ч 10 мин · осталось
/// 2 ч 30 мин».
String formatSeasonRuntime(AppLocalizations l, RuntimeTotal t) => [
  if (t.episodes > 0) l.showEpisodeCount(t.episodes),
  if (t.totalMs > 0) formatSpan(l, t.totalMs, approx: t.estimated),
  if (t.totalMs > 0) formatLeftOf(l, t),
].where((s) => s.isNotEmpty).join(' · ');

/// A started movie (UI-056): «всего 2 ч 28 мин · осталось 40 мин», the
/// same formula as a show; just the time left when the length is unknown.
/// The length is the one the player saw: the page, Home and the player say
/// the same (BUG-519). [totalMs] is for progress without a length.
String formatMovieProgress(AppLocalizations l, Progress p, {int? totalMs}) {
  final total = p.durationMs > 0 ? p.durationMs : totalMs ?? 0;
  if (total <= 0) return formatRemaining(l, p);
  final left = (total - p.positionMs).clamp(0, total);
  return [
    l.formatTotal(formatSpan(l, total)),
    p.watched ? l.formatAllWatched : l.formatLeft(formatSpan(l, left)),
  ].join(' · ');
}

/// «ещё 23 мин» / «ещё 1 ч 5 мин» on the still of a started item (UI-037).
String watchedLeft(AppLocalizations l, Progress p) {
  final left = ((p.durationMs - p.positionMs) / 60000).round().clamp(
    1,
    1 << 20,
  );
  return left >= 60
      ? l.watchedHoursMinutesLeft(left ~/ 60, left % 60)
      : l.watchedMinutesLeft(left);
}

String episodeCode(AppLocalizations l, LibraryItem e) =>
    l.showEpisodeCode(e.season ?? 0, e.episode ?? 0);

/// Seed for generated album art: the folder of the track (shared by an album).
String albumSeedFor(LibraryItem track) {
  final folder = folderOfPath(track.filePath);
  return folder != track.filePath ? folder : (track.album ?? track.title);
}

/// Groups tracks into albums, preserving first-seen order.
List<Album> groupAlbums(AppLocalizations l, List<LibraryItem> tracks) {
  final map = <String, Album>{};
  for (final t in tracks) {
    final key = '${t.artist ?? ''}\u0000${t.album ?? ''}';
    map
        .putIfAbsent(
          key,
          () => Album(
            t.album ?? l.musicUnknownAlbum,
            t.artist ?? l.musicUnknownArtist,
            t.year,
            albumSeedFor(t),
            t,
          ),
        )
        .tracks
        .add(t);
  }
  for (final a in map.values) {
    a.tracks.sort((x, y) => (x.trackNumber ?? 0).compareTo(y.trackNumber ?? 0));
  }
  return map.values.toList();
}

class Album {
  Album(this.title, this.artist, this.year, this.artSeed, [this.artItem]);
  final String title;

  /// The track whose picture is the cover.
  final LibraryItem? artItem;
  final String artist;
  final int? year;
  final String artSeed;
  final List<LibraryItem> tracks = [];
}

/// A file's place for people (DSN-045): the folder of the app's container on
/// an iPhone is «This device», an address is the server and its folders, the
/// rest of the path stays as it is. On Android the memory of the phone is
/// this device too, and the app's own folder there is one nobody can open
/// (BUG-513).
String displayFilePath(AppLocalizations l, String path) {
  if (_androidPrivate.hasMatch(path)) return l.devicesThisDeviceTag;
  if (_androidShared.firstMatch(path) case final m?) {
    final rest = path.substring(m.end).split('/').where((s) => s.isNotEmpty);
    return [l.devicesThisDeviceTag, ...rest].join(' / ');
  }
  if (_address.firstMatch(path) case final a?) {
    // BUG-459: no scheme, no sign-in, and names as people wrote them.
    return [
      a[1]!,
      for (final part in path.substring(a.end).split('/'))
        if (part.isNotEmpty) _decoded(part),
    ].join(' / ');
  }
  final m = _iosContainer.firstMatch(path);
  if (m == null) {
    // BUG-220: of a folder of another app, only what «Files» shows.
    final other = _iosOther.firstMatch(path);
    if (other == null) return path;
    // «File Provider Storage» is what «Files» calls «On My iPhone».
    final shown = other[1]!.replaceFirst(_onMyIphone, '');
    return shown.isEmpty
        ? l.devicesThisDeviceTag
        : shown.replaceAll('/', ' / ');
  }
  final rest = path.substring(m.end).split('/').where((s) => s.isNotEmpty);
  // BUG-157: «Library/…» is nothing a person can find in the Files app.
  final hidden = rest.isEmpty || rest.first == 'Library';
  return [l.devicesThisDeviceTag, if (!hidden) ...rest].join(' / ');
}

final _androidPrivate = RegExp(
  r'^(?:file://)?/data/(?:data|user/\d+|user_de/\d+)/[^/]+(?:/|$)',
);

final _androidShared = RegExp(
  r'^(?:file://)?(?:/storage/emulated/\d+|/sdcard)(?:/|$)',
);

final _address = RegExp(
  r'^(?!file:)[a-z][a-z0-9+.-]*://(?:[^/@]*@)?([^/@]+)(?=/|$)',
);

/// [part] without `%20`; as it is where the percent sign is its own.
String _decoded(String part) {
  try {
    return Uri.decodeComponent(part);
  } on ArgumentError {
    return part;
  } on FormatException {
    return part;
  }
}

final _iosOther = RegExp(
  r'^(?:file://)?/.*/(?:Containers/Shared/AppGroup/[0-9A-Fa-f-]{36}'
  r'|Library/Mobile(?: |%20)Documents/[^/]+)/(.+?)/?$',
);

final _onMyIphone = RegExp(r'^File(?: |%20)Provider(?: |%20)Storage(?:/|$)');

final _iosContainer = RegExp(
  r'^(?:file://)?/.*/Containers/Data/Application/[0-9A-Fa-f-]{36}(?:/Documents)?(?:/|$)',
);

/// «June 2026», with a capital in every language: the heading of a part of a
/// line of time (DSN-054).
String monthName(BuildContext context, DateTime t) {
  final locale = Localizations.localeOf(context).toLanguageTag();
  final words = DateFormat.yMMMM(locale).format(t);
  return words.isEmpty
      ? words
      : '${words[0].toUpperCase()}${words.substring(1)}';
}
