// SPDX-License-Identifier: MPL-2.0
//
// Handoff between an iPhone, an iPad and a Mac of one iCloud account (UI-082,
// ADR-NNNN), on the channel `app.kinolune/title_handoff`
// (darwin/Handoff/TitleHandoff.swift): the title page or the film on screen
// is offered to the other devices, and they open it with the link
// `kinolune://handoff` (app_links.dart). Not the handoff of the sync family
// (SYNC-003, sync/handoff.dart), which needs paired devices.
//
// Ids of the library are of one database. Over the air goes the key the sync
// uses (docs/api/sync-protocol.md §7.2, §7.4), so only what has a TMDB id is
// offered. A title of a personal library or of another server has none here.
//
// With App Lock, a PIN on the active profile, a restricted profile (also of
// a kid) or «just watch» nothing is offered, and an offer ends at once.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:pa_player/pa_player.dart' show PlayerEngine;

import '../integration/library.dart';
import '../services/app_services.dart';
import '../shell/section_active.dart';
import '../sources/server_family.dart' show familyItemPrefix;

final _titleKey = RegExp(r'^tmdb:(movie|tv):(\d{1,10})$');
final _episodeKey = RegExp(r'^tmdb:episode:(\d{1,10}):(\d{1,6}):(\d{1,6})$');

/// Whether [key] names a title the way [handoffKey] does.
bool isHandoffKey(String key) =>
    _titleKey.hasMatch(key) || _episodeKey.hasMatch(key);

/// The name of item [id] on every device; null if it has none or must stay
/// here. The item is read anew: a page may show another numbering of the
/// episodes (UI-010), and a file may have moved to a personal library.
Future<String?> handoffKey(Library library, String id) async {
  if (id.startsWith(familyItemPrefix)) return null;
  final item = await library.item(id);
  if (item == null) return null;
  switch (item.kind) {
    case ItemKind.movie:
      return item.tmdbId == null ? null : 'tmdb:movie:${item.tmdbId}';
    case ItemKind.show:
      return item.tmdbId == null ? null : 'tmdb:tv:${item.tmdbId}';
    case ItemKind.episode:
      final showId = item.showId;
      if (showId == null || item.season == null || item.episode == null) {
        return null;
      }
      final show = (await library.item(showId))?.tmdbId;
      return show == null
          ? null
          : 'tmdb:episode:$show:${item.season}:${item.episode}';
    case ItemKind.track:
      return null;
  }
}

/// The title [key] names in this library; null if it is not here (or hidden
/// from the active profile). Never one that is only alike.
Future<LibraryItem?> titleOfHandoffKey(Library library, String key) async {
  if (_titleKey.firstMatch(key) case final m?) {
    final tmdb = int.parse(m[2]!);
    final titles =
        await (m[1] == 'movie' ? library.movies() : library.shows()).first;
    return titles.where((t) => t.tmdbId == tmdb).firstOrNull;
  }
  final m = _episodeKey.firstMatch(key);
  if (m == null) return null;
  final [tmdb, season, episode] = [
    for (var i = 1; i < 4; i++) int.parse(m[i]!),
  ];
  for (final show in await library.shows().first) {
    if (show.tmdbId != tmdb) continue;
    for (final e in await library.episodes(show.id).first) {
      if (e.season == season && e.episode == episode) return e;
    }
  }
  return null;
}

/// The title pages on screen, the newest last.
class TitlePages extends ChangeNotifier {
  TitlePages();

  /// The pages of the process ([TitlePage] tells it).
  static final instance = TitlePages();

  final _open = <Object, (AppServices, String)>{};

  /// The item of the page in front in the app of [services]; null without
  /// one. The demo has services of its own.
  String? frontOf(AppServices services) =>
      _open.values.where((p) => identical(p.$1, services)).lastOrNull?.$2;

  void show(Object page, AppServices services, String itemId) {
    if (_open.containsKey(page)) return;
    _open[page] = (services, itemId);
    notifyListeners();
  }

  void hide(Object page) {
    if (_open.remove(page) != null) notifyListeners();
  }
}

/// The page of [item]: known to [TitlePages] while it is on screen, not under
/// another page or the player nor in a section that is not shown.
class TitlePage extends StatefulWidget {
  const TitlePage({super.key, required this.item, required this.child});

  final LibraryItem item;
  final Widget child;

  @override
  State<TitlePage> createState() => _TitlePageState();
}

class _TitlePageState extends State<TitlePage> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A route under an opaque one has its tickers off.
    final section = SectionActive.of(context);
    if (section && TickerMode.valuesOf(context).enabled) {
      TitlePages.instance.show(this, Services.read(context), widget.item.id);
    } else {
      TitlePages.instance.hide(this);
    }
  }

  @override
  void dispose() {
    TitlePages.instance.hide(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Offers what is on screen to the other devices. One per app.
class TitleHandoff {
  TitleHandoff(
    this.services, {
    this.channel = const MethodChannel('app.kinolune/title_handoff'),
    bool? supported,
    TitlePages? pages,
    DateTime Function() clock = DateTime.now,
  }) : supported =
           supported ?? (!kIsWeb && (Platform.isIOS || Platform.isMacOS)),
       _pages = pages ?? TitlePages.instance,
       _clock = clock;

  /// How often a playing film is reported while nothing happens to it. The
  /// native side counts on in between.
  static const refresh = Duration(seconds: 10);

  /// A position this far from the expected one is reported at once: a seek,
  /// or a stream that stood still.
  static const drift = Duration(seconds: 2);

  final AppServices services;
  final MethodChannel channel;
  final bool supported;
  final TitlePages _pages;
  final DateTime Function() _clock;

  bool _on = false;
  PlayerEngine? _engine;

  /// What is on screen, and its key once it is known.
  ({String id, bool film})? _shown;
  String? _key;

  /// The native side has an offer.
  bool _offered = false;

  /// Grows with [_shown]: an answer for the one before is late.
  int _turn = 0;

  // The film as the player last moved it, and as it was last reported.
  Duration _position = Duration.zero;
  bool _playing = false;
  DateTime? _movedAt;
  ({Duration position, DateTime at, double rate, bool playing})? _sent;

  void start() {
    if (!supported || _on) return;
    _on = true;
    services.profileControl.addListener(_look);
    services.handoff.session.addListener(_look);
    _pages.addListener(_look);
    _look();
  }

  void dispose() {
    if (!_on) return;
    services.profileControl.removeListener(_look);
    services.handoff.session.removeListener(_look);
    _pages.removeListener(_look);
    _follow(null);
    _shown = null;
    _turn++;
    _clear();
    _on = false;
  }

  /// Nothing may leave the app, or whose it is is not known.
  bool get _hidden {
    final p = services.profileControl;
    if (!p.available) return false;
    return p.active == null ||
        !p.mayLeaveApp ||
        p.locked ||
        p.restricted ||
        p.justWatchActive;
  }

  ({String id, bool film})? get _onScreen {
    final id = services.handoff.playingItemId;
    final s = _engine?.state.value;
    if (id != null && s != null) {
      // Not before the file is open, nor after the end.
      final over = s.completed && s.nearEnd;
      if (s.duration > Duration.zero && !over) return (id: id, film: true);
    }
    final page = _pages.frontOf(services);
    return page == null ? null : (id: page, film: false);
  }

  void _look() {
    if (!_on) return;
    _follow(services.handoff.engine);
    final now = _hidden ? null : _onScreen;
    if (now == _shown) return;
    _shown = now;
    _turn++;
    _clear();
    if (now != null) unawaited(_offer(now, _turn));
  }

  void _clear() {
    _key = null;
    _sent = null;
    if (!_offered) return;
    _offered = false;
    unawaited(_call('clear'));
  }

  Future<void> _offer(({String id, bool film}) title, int turn) async {
    String? key;
    try {
      key = await handoffKey(services.library, title.id);
    } catch (e) {
      debugPrint('Title handoff: no key: $e');
    }
    if (key == null || turn != _turn) return;
    _key = key;
    if (title.film) {
      _report();
    } else {
      _offered = true;
      await _call('set', {'key': key});
    }
  }

  void _follow(PlayerEngine? engine) {
    if (identical(engine, _engine)) return;
    _engine?.state.removeListener(_onEngine);
    _engine = engine;
    _movedAt = null;
    engine?.state.addListener(_onEngine);
  }

  void _onEngine() {
    final s = _engine?.state.value;
    if (s == null) return;
    if (s.position != _position || s.playing != _playing) {
      _position = s.position;
      _playing = s.playing;
      _movedAt = _clock();
    }
    _look();
    _report();
  }

  /// Tells the native side where the film is, unless it can tell itself.
  void _report() {
    final key = _key;
    final s = _engine?.state.value;
    if (key == null || s == null || _shown?.film != true) return;
    final now = _clock();
    final sent = _sent;
    if (sent != null && sent.playing == s.playing && sent.rate == s.rate) {
      final passed = sent.playing ? now.difference(sent.at) : Duration.zero;
      final off = (s.position - sent.position - passed * sent.rate).abs();
      if (off <= drift && passed < refresh) return;
    }
    // A paused film was there when it stopped, not now.
    final at = s.playing ? now : _movedAt ?? now;
    _sent = (position: s.position, at: at, rate: s.rate, playing: s.playing);
    _offered = true;
    unawaited(
      _call('set', {
        'key': key,
        'position': s.position.inMilliseconds,
        'at': at.millisecondsSinceEpoch,
        'rate': s.rate,
        'playing': s.playing,
        'duration': s.duration.inMilliseconds,
      }),
    );
  }

  Future<void> _call(String method, [Object? arguments]) async {
    try {
      await channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      return;
    } on PlatformException catch (e) {
      debugPrint('Title handoff: $e');
    }
  }
}
