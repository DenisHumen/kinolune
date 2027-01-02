// SPDX-License-Identifier: MPL-2.0
//
// The place of the film on the bottom panel of Kinolune OS Desktop (DSN-078,
// docs/design/os-v3/panel/README.md): what was started and not finished. What
// plays now the panel takes from MPRIS (package `pa_media_session`).
//
// The panel (the Plasma applet `org.kinolune.film`) is another process and
// shows the title while the app does not run, so the app keeps two files in
// `$XDG_STATE_HOME/kinolune/` (`~/.local/state/kinolune/` without it). Each is
// written under another name and renamed, and only when it changed. A reader
// watches the folder, not the file, and takes a file it cannot read, or one
// with another `version`, for a missing one.
//
// `continue.json`, only while there is something to offer:
//
//   {"version": 1, "titles": [{
//     "id": "…",              the id in the library of this profile
//     "title": "The Show",    the film, or the show of an episode
//     "line": "S1 · E2",      the episode in the language of the app; null
//                             for a film
//     "part": 0.42,           the watched share, 0.01…1; null when the
//                             length is not known
//     "minutes": 9,           minutes left, rounded as in the app, at least 1;
//                             null like `part`
//     "picture": "/…/x.png",  16:9, 720x405; null until there is one
//     "link": "kinolune://play/…"   goes on with it; `kinolune://item/<id>`
//                             is its page
//   }]}
//
// One to three titles, the one watched last first: the Continue row of Home
// without the titles hidden from it. The pictures are in `panel/` beside the
// file and go away with their titles.
//
// `panel.json`, from the first start of the app on:
//
//   {"version": 1, "slot": "shown", "library": "ready"}
//
// * `slot`: `shown`; `off` — the switch in the settings is off, show only
//   what plays; `child` — a children's, limited or «just watch» profile, show
//   nothing at all.
// * `library`: `ready` or `empty` (offer «Add films»).
//
// No `panel.json`: the app was never started here, which is the same as an
// empty library. With `shown` and `ready` and no `continue.json`, everything
// is watched, or a PIN keeps the titles inside: offer the library.
//
// The panel is seen by anybody who passes by. With App Lock, a PIN on the
// profile or nobody chosen yet there are no titles, and they go away at once
// ([ProfileController.mayShowOnDesktop], the same rule as for MPRIS).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/home_feed.dart';
import '../services/app_services.dart';
import '../widgets/format.dart' show episodeCode;
import '../widgets/local_pictures.dart';
import 'app_links.dart' show AppLink;
import 'continue_widget.dart' show ContinueCard, ContinueWidget;

/// Keeps the files of the panel. One per [AppServices].
class DesktopPanel {
  DesktopPanel(
    this.services, {
    Directory? folder,
    bool? supported,
    Future<Uint8List?> Function(ContinueCard card)? picture,
    this.delay = const Duration(seconds: 1),
  }) : supported = supported ?? present,
       folder = folder ?? _stateFolder(Platform.environment),
       _picture = picture ?? _render;

  /// Titles of the menu of the panel; the panel itself shows the first.
  static const limit = 3;

  /// A picture in pixels: 240x135 of the menu on a 4K television (300 %).
  static const pictureWidth = 720, pictureHeight = 405;

  static const version = 1;

  /// This computer has the panel of Kinolune OS: the switch in the settings
  /// is there, and the files are written. Elsewhere nobody would read them.
  static bool get present => debugPresent ?? _present;

  @visibleForTesting
  static bool? debugPresent;

  static final bool _present =
      !kIsWeb &&
      Platform.isLinux &&
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      hasApplets(Platform.environment);

  /// Whether an applet of Kinolune is installed for Plasma.
  @visibleForTesting
  static bool hasApplets(Map<String, String> env) {
    final home = env['HOME'] ?? '';
    final own = _absolute(env['XDG_DATA_HOME']) ?? '$home/.local/share';
    final shared = env['XDG_DATA_DIRS'] ?? '';
    for (final data in [
      own,
      ...(shared.isEmpty ? '/usr/local/share:/usr/share' : shared).split(':'),
    ]) {
      try {
        final applets = Directory('$data/plasma/plasmoids').listSync();
        if (applets.any(
          (a) => a.path.split('/').last.startsWith('org.kinolune.'),
        )) {
          return true;
        }
      } on FileSystemException {
        // No such folder.
      }
    }
    return false;
  }

  static String? _absolute(String? path) =>
      path != null && path.startsWith('/') ? path : null;

  static Directory _stateFolder(Map<String, String> env) => Directory(
    '${_absolute(env['XDG_STATE_HOME']) ?? '${env['HOME']}/.local/state'}'
    '/kinolune',
  );

  final AppServices services;
  final bool supported;
  final Directory folder;

  /// Changes within this time make one write (the player saves its place
  /// every few seconds).
  final Duration delay;
  final Future<Uint8List?> Function(ContinueCard card) _picture;

  late final _titles = File('${folder.path}/continue.json');
  late final _state = File('${folder.path}/panel.json');
  late final _pictures = Directory('${folder.path}/panel');

  bool _on = false;
  StreamSubscription<Object?>? _row;
  int? _profile;

  /// The row, and whether the library has nothing at all; null until read.
  ({List<ContinueEntry> row, bool empty})? _seen;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;

  /// Pictures on their way, and those that did not come (tried again when
  /// the app is next in front).
  final _loading = <String>{};
  final _failed = <String>{};

  void start() {
    if (!supported || _on) return;
    _on = true;
    services.profileControl.addListener(_onChange);
    services.desktopPanel.addListener(_onChange);
    services.locale.addListener(_schedule);
    services.addListener(_onChange);
    _lifecycle = AppLifecycleListener(
      onShow: () {
        if (_failed.isEmpty) return;
        _failed.clear();
        _schedule();
      },
      // The app may be closed before the timer.
      onHide: () {
        if (_timer?.isActive ?? false) _publish();
      },
    );
    _onChange();
  }

  /// Takes the titles away: the library of these [services] is left. Not
  /// called when the app is closed: the panel goes on offering them.
  void dispose() {
    if (!_on) return;
    _unfollow();
    _removeTitles();
    _on = false;
    _lifecycle?.dispose();
    services.profileControl.removeListener(_onChange);
    services.desktopPanel.removeListener(_onChange);
    services.locale.removeListener(_schedule);
    services.removeListener(_onChange);
  }

  /// Nobody has been chosen: it is not known whose titles these are.
  bool get _nobody {
    final p = services.profileControl;
    return p.available && p.active == null;
  }

  /// `slot` of `panel.json`.
  String get _slot {
    final p = services.profileControl;
    if (p.restricted || p.justWatchActive) return 'child';
    return services.desktopPanel.value ? 'shown' : 'off';
  }

  bool get _mayShow =>
      !_nobody &&
      services.profileControl.mayShowOnDesktop &&
      services.desktopPanel.value;

  void _onChange() {
    if (!_on || !services.loaded) return;
    final profile = services.profileControl.active?.id;
    final left = _nobody || (_row != null && profile != _profile);
    if (left) _unfollow();
    // Now, not with the next write. What the last run wrote stays until this
    // one has read the row: the same profile goes on.
    if (left || !_mayShow) _removeTitles();
    if (_nobody) return;
    if (_row == null) {
      _profile = profile;
      _follow();
    } else {
      _schedule();
    }
  }

  void _follow() {
    final feed = HomeFeed(services.library, hidden: services.continueHidden);
    _row = feed
        .continueRow()
        .asyncMap((all) async {
          // Twitch records are not in the library and have no link.
          final row = [
            for (final e in all)
              if (e.item != null) e,
          ].take(limit).toList();
          await findPosters([
            for (final e in row) ...[e.show, e.item],
          ]);
          return (row: row, empty: row.isEmpty && await _nothing());
        })
        .listen(
          (seen) {
            _seen = seen;
            _schedule();
          },
          onError: (Object e) {
            debugPrint('Desktop panel: $e');
            _seen = null;
            _removeTitles();
          },
        );
  }

  void _unfollow() {
    _timer?.cancel();
    unawaited(_row?.cancel());
    _row = null;
    _seen = null;
    _failed.clear();
  }

  /// No film, show or track.
  Future<bool> _nothing() async {
    for (final kind in const [ItemKind.movie, ItemKind.show, ItemKind.track]) {
      final some = services.library.recentlyAdded(kind: kind, limit: 1);
      if ((await some.first).isNotEmpty) return false;
    }
    return true;
  }

  void _schedule() {
    if (!_on || (_timer?.isActive ?? false)) return;
    _timer = Timer(delay, _publish);
  }

  void _publish() {
    _timer?.cancel();
    final seen = _seen;
    if (!_on || seen == null || _nobody) return;
    _write(_state, {
      'version': version,
      'slot': _slot,
      'library': seen.empty ? 'empty' : 'ready',
    });
    if (!_mayShow || seen.row.isEmpty) return _removeTitles();
    final l = lookupAppLocalizations(
      services.locale.value ?? services.systemLocale(),
    );
    final wanted = <String>{};
    _write(_titles, {
      'version': version,
      'titles': [
        for (final e in seen.row) _title(l, e, _pictureOf(_card(e), wanted)),
      ],
    });
    _sweep(wanted);
  }

  static ContinueCard _card(ContinueEntry e) => ContinueCard(
    id: e.item!.id,
    title: e.title,
    artSeed: e.show?.id ?? e.item!.id,
    artUrl: [
      e.imageUrl,
      e.show?.posterUrl,
      e.item!.posterUrl,
    ].where((u) => u != null && u.isNotEmpty).firstOrNull,
  );

  static Map<String, Object?> _title(
    AppLocalizations l,
    ContinueEntry e,
    String? picture,
  ) {
    final length = e.progress.durationMs;
    final left = length - e.progress.positionMs;
    return {
      'id': e.item!.id,
      'title': e.title,
      'line': e.kind == ContinueKind.episode ? episodeCode(l, e.item!) : null,
      'part': length <= 0
          ? null
          : (e.progress.positionMs * 100 ~/ length).clamp(1, 100) / 100,
      'minutes': length <= 0 ? null : math.max(1, (left / 60000).round()),
      'picture': picture,
      'link': AppLink.play(e.item!.id),
    };
  }

  /// The file of the picture of [card], if it is there; otherwise it is on
  /// its way, and the next write has it.
  String? _pictureOf(ContinueCard card, Set<String> wanted) {
    final name = card.poster;
    if (name == null) return null;
    wanted.add(name);
    final file = File('${_pictures.path}/$name.png');
    if (file.existsSync()) return file.path;
    unawaited(_load(card, name, file));
    return null;
  }

  Future<void> _load(ContinueCard card, String name, File file) async {
    if (_failed.contains(name) || !_loading.add(name)) return;
    Uint8List? png;
    try {
      png = await _picture(card);
    } catch (e) {
      debugPrint('Desktop panel: no picture: $e');
    }
    _loading.remove(name);
    // A lock, another profile, or the title has left the row.
    final row = _seen?.row ?? const <ContinueEntry>[];
    if (!_on || !_mayShow || !row.any((e) => _card(e).poster == name)) return;
    if (png == null || !_replace(file, (f) => f.writeAsBytesSync(png!))) {
      _failed.add(name);
      return;
    }
    _schedule();
  }

  static Future<Uint8List?> _render(ContinueCard card) =>
      ContinueWidget.renderArt(
        card,
        width: pictureWidth,
        height: pictureHeight,
      );

  /// Pictures of titles that have left; after the list without them.
  void _sweep(Set<String> wanted) {
    try {
      if (!_pictures.existsSync()) return;
      for (final f in _pictures.listSync()) {
        final name = f.path.split('/').last;
        if (!wanted.contains(name.split('.').first)) f.deleteSync();
      }
    } on FileSystemException catch (e) {
      debugPrint('Desktop panel: ${e.message}');
    }
  }

  void _removeTitles() {
    try {
      if (_titles.existsSync()) _titles.deleteSync();
      if (_pictures.existsSync()) _pictures.deleteSync(recursive: true);
    } on FileSystemException catch (e) {
      debugPrint('Desktop panel: not removed: ${e.message}');
    }
  }

  void _write(File file, Map<String, Object?> content) {
    final text = '${jsonEncode(content)}\n';
    try {
      // What is there counts, not what was written last: an earlier run, or
      // a file somebody removed.
      if (file.existsSync() && file.readAsStringSync() == text) return;
    } on FileSystemException {
      // Written anew.
    }
    _replace(file, (f) => f.writeAsStringSync(text));
  }

  /// The whole file or the old one: never a half.
  static bool _replace(File file, void Function(File file) write) {
    final next = File('${file.path}.new');
    try {
      file.parent.createSync(recursive: true);
      write(next);
      next.renameSync(file.path);
      return true;
    } on FileSystemException catch (e) {
      debugPrint('Desktop panel: not written: ${e.message}');
      return false;
    }
  }
}
