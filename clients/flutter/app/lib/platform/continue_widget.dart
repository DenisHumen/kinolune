// SPDX-License-Identifier: MPL-2.0
//
// The home screen widget «Продолжить просмотр» of an iPhone and iPad
// (UI-040, ADR-NNNN), on the channel `app.kinolune/continue_widget`
// (ios/Runner/ContinueWidgetBridge.swift). The widget is another process: it
// reads a small snapshot from the App Group container, which this class keeps
// in step with the Continue row of Home. On a Mac (UI-078) the widget is on
// the desktop and reads a folder of the app. The same titles go to the menu
// of the app's icon ([SystemShortcuts]).
//
// The home screen is seen by anybody, before any PIN. With App Lock or a PIN
// on the active profile there is no snapshot at all, and it goes away at
// once on a profile switch and a sign-out. The snapshot holds only what the
// widget draws: ids, titles, episode numbers, the watched share and posters.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../screens/home_feed.dart';
import '../services/app_services.dart';
import '../widgets/artwork.dart';
import '../widgets/artwork_image.dart';
import '../widgets/local_pictures.dart';
import 'system_shortcuts.dart';

/// A started film or episode on the widget.
@immutable
class ContinueCard {
  const ContinueCard({
    required this.id,
    required this.title,
    required this.artSeed,
    this.season,
    this.episode,
    this.percent,
    this.artUrl,
  });

  /// The library id of `kinolune://play/<id>`.
  final String id;

  /// The film, or the show of an episode.
  final String title;
  final int? season;
  final int? episode;

  /// The watched share, 1…100; null when the length is not known.
  final int? percent;
  final String? artUrl;
  final String artSeed;

  /// The poster's file name (without an extension); null without a poster.
  String? get poster {
    final url = artUrl;
    if (url == null || url.isEmpty) return null;
    // Drawn art depends on the seed; the URL of the core's stream proxy has a
    // token of this run in it.
    final own = url.startsWith(kDemoArtScheme) || isLoopbackUrl(url);
    final key = own ? 'seed:$artSeed' : url;
    return 'p${_fnv(key, 0x811c9dc5)}${_fnv(key, 0x01000193)}';
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'title': title,
    'season': season,
    'episode': episode,
    'percent': percent,
    'poster': poster,
  };

  static String _fnv(String s, int start) {
    var h = start;
    for (final c in utf8.encode(s)) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }
}

/// The films and episodes of the Continue row, as the widget shows them.
/// Twitch records are not in the library, so they have no `play` link.
List<ContinueCard> continueCards(List<ContinueEntry> row) => [
  for (final e in row)
    if (e.item case final item?)
      ContinueCard(
        id: item.id,
        title: e.title,
        season: e.kind == ContinueKind.episode ? item.season : null,
        episode: e.kind == ContinueKind.episode ? item.episode : null,
        percent: e.progress.durationMs <= 0
            ? null
            : (e.progress.positionMs * 100 ~/ e.progress.durationMs).clamp(
                1,
                100,
              ),
        artUrl: e.show?.posterUrl ?? item.posterUrl,
        artSeed: e.show?.id ?? item.id,
      ),
].take(ContinueWidget.limit).toList();

/// Keeps the snapshot of the widget. One per [AppServices].
class ContinueWidget {
  ContinueWidget(
    this.services, {
    this.channel = const MethodChannel('app.kinolune/continue_widget'),
    this.account,
    this.signedIn,
    this.shortcuts,
    Future<Uint8List?> Function(ContinueCard card)? poster,
    bool? supported,
    this.delay = const Duration(seconds: 1),
  }) : _poster = poster ?? renderPoster,
       supported =
           supported ?? (!kIsWeb && (Platform.isIOS || Platform.isMacOS));

  /// Cards of the largest widget.
  static const limit = 8;

  /// Posters in pixels: the largest place for one is 100 points wide.
  static const posterWidth = 300, posterHeight = 450;

  final AppServices services;
  final MethodChannel channel;
  final bool supported;

  /// The cloud account, if this build has one, and whether it is signed in.
  final Listenable? account;
  final bool Function()? signedIn;

  /// The menu of the app's icon; works without the widget, too.
  final SystemShortcuts? shortcuts;

  /// Changes within this time make one write (the player saves its place
  /// every few seconds).
  final Duration delay;
  final Future<Uint8List?> Function(ContinueCard card) _poster;

  StreamSubscription<Object?>? _row;
  List<ContinueCard>? _cards;
  int? _profile;
  bool _signedIn = false;
  bool _on = false;

  /// There may be a widget to write for; [start] asks.
  late bool _writes = supported;
  bool _following = false;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;

  /// The items written last; null when nothing is there.
  String? _written;

  /// Whether the container may still hold something (at first: what an
  /// earlier run left).
  bool _dirty = true;

  /// Posters ready to go with the next write, on their way, and those that
  /// did not come (tried again when the app is next in front).
  final _ready = <String, Uint8List>{};
  final _loading = <String>{};
  final _failed = <String>{};

  Future<void> start() async {
    _on = true;
    _writes = supported && await _hasWidget();
    final icon = _on && (await shortcuts?.start() ?? false);
    if (!_writes && !icon) _on = false;
    if (!_on) return;
    _signedIn = signedIn?.call() ?? false;
    account?.addListener(_onAccount);
    services.profileControl.addListener(_onChange);
    services.addListener(_onChange);
    _lifecycle = AppLifecycleListener(
      onShow: () {
        if (_failed.isEmpty) return;
        _failed.clear();
        _written = null;
        _schedule();
      },
      // The app may sleep before the timer.
      onHide: () {
        if (_timer?.isActive ?? false) _publish();
      },
    );
    _onChange();
  }

  /// iOS 17 with the App Group of a signed build, or macOS 14.
  Future<bool> _hasWidget() async {
    try {
      return await channel.invokeMethod<bool>('supported') == true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      debugPrint('Continue widget: $e');
      return false;
    }
  }

  /// Takes the snapshot away: the library of these [services] is left.
  void dispose() {
    if (!_on) return;
    _withdraw();
    _on = false;
    shortcuts?.dispose();
    _lifecycle?.dispose();
    account?.removeListener(_onAccount);
    services.profileControl.removeListener(_onChange);
    services.removeListener(_onChange);
  }

  /// The active profile may not be shown outside the app, or is not known.
  bool get _hidden {
    final p = services.profileControl;
    return p.appLock ||
        p.locked ||
        (p.available && p.active == null) ||
        (p.active?.hasPin ?? false);
  }

  void _onAccount() {
    final now = signedIn?.call() ?? false;
    final out = _signedIn && !now;
    _signedIn = now;
    // The library stays on the device (UI-040): what is left comes again.
    if (out) {
      _withdraw();
      _onChange();
    }
  }

  void _onChange() {
    if (!_on || !services.loaded) return;
    final profile = services.profileControl.active?.id;
    if (_hidden || (_following && profile != _profile)) _withdraw();
    if (_hidden || _following) return;
    _following = true;
    _profile = profile;
    _row = HomeFeed(services.library, hidden: services.continueHidden)
        .continueRow(withNext: true)
        .asyncMap((row) async {
          await findPosters([
            for (final e in row.take(limit)) ...[e.show, e.item],
          ]);
          return row;
        })
        .listen(
          (row) {
            _cards = continueCards(row);
            _schedule();
          },
          onError: (Object e) {
            debugPrint('Continue widget: $e');
            _withdraw();
          },
        );
  }

  /// Off the home screen now, and nothing of the old row comes back.
  void _withdraw() {
    _timer?.cancel();
    unawaited(_row?.cancel());
    _row = null;
    _following = false;
    _cards = null;
    _ready.clear();
    _failed.clear();
    shortcuts?.show(const []);
    _clear();
  }

  void _clear() {
    _written = null;
    if (!_dirty || !_writes) return;
    _dirty = false;
    unawaited(_call('clear'));
  }

  /// The app is not in front: iOS may stop it before a timer fires.
  static bool get _away => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused => true,
    _ => false,
  };

  void _schedule() {
    if (!_on) return;
    // The place the player saves on the way out comes after [onHide].
    if (_away) return _publish();
    if (_timer?.isActive ?? false) return;
    _timer = Timer(delay, _publish);
  }

  /// Sends the row as it is, with the posters at hand; the answer names the
  /// posters the container lacks, and they follow. The call leaves here
  /// without a wait, so a later [_withdraw] always comes after it.
  void _publish() {
    _timer?.cancel();
    final cards = _cards;
    if (!_on || cards == null) return;
    if (_hidden || services.profileControl.active?.id != _profile) {
      _onChange();
      return;
    }
    shortcuts?.show(cards);
    if (cards.isEmpty) return _clear();
    if (!_writes) return;
    final items = [for (final c in cards) c.toMap()];
    final json = jsonEncode(items);
    if (json == _written && _ready.isEmpty) return;
    _written = json;
    _dirty = true;
    final posters = Map.of(_ready);
    _ready.clear();
    unawaited(
      _call('publish', {'items': items, 'posters': posters}).then((missing) {
        if (missing is! List) return;
        // The row may have come again meanwhile, or be gone (a lock).
        for (final c in _cards ?? const <ContinueCard>[]) {
          if (!missing.contains(c.poster)) continue;
          if (posters.containsKey(c.poster)) {
            // Sent and not taken: the same bytes again would not help.
            _failed.add(c.poster!);
          } else {
            unawaited(_load(c));
          }
        }
      }),
    );
  }

  Future<void> _load(ContinueCard card) async {
    final name = card.poster!;
    if (_failed.contains(name) || !_loading.add(name)) return;
    Uint8List? png;
    try {
      png = await _poster(card);
    } catch (e) {
      debugPrint('Continue widget: no poster: $e');
    }
    _loading.remove(name);
    // Another profile, a lock, or the title has left the row.
    if (!(_cards?.any((c) => c.poster == name) ?? false)) return;
    if (png == null) {
      _failed.add(name);
    } else {
      _ready[name] = png;
      _schedule();
    }
  }

  Future<Object?> _call(String method, [Object? args]) async {
    try {
      return await channel.invokeMethod<Object?>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('Continue widget: $e');
      // Not done: the next change does it again.
      _written = null;
      _dirty = true;
      return null;
    }
  }

  /// The poster of [card], cut to 2:3 and small, as PNG (the native side
  /// keeps a JPEG); null when it cannot be had now.
  static Future<Uint8List?> renderPoster(ContinueCard card) =>
      renderArt(card, width: posterWidth, height: posterHeight);

  /// The picture of [card], cut to [width] x [height], as PNG.
  static Future<Uint8List?> renderArt(
    ContinueCard card, {
    required int width,
    required int height,
  }) async {
    final url = card.artUrl;
    if (url == null) return null;
    final size = Size(width.toDouble(), height.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (url.startsWith(kDemoArtScheme)) {
      paintGeneratedArt(
        canvas,
        size,
        card.artSeed,
        width > height ? ArtStyle.backdrop : ArtStyle.poster,
      );
    } else {
      final info = await loadArt(url, width);
      if (info == null) return null;
      paintImage(
        canvas: canvas,
        rect: Offset.zero & size,
        image: info.image,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
      );
      info.dispose();
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  /// The picture at [url], [width] pixels wide; null when it cannot be had.
  static Future<ImageInfo?> loadArt(String url, int width) {
    final done = Completer<ImageInfo?>();
    final stream = artworkProvider(
      url,
      width: width,
    ).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        done.isCompleted ? info.dispose() : done.complete(info);
      },
      onError: (_, _) {
        stream.removeListener(listener);
        if (!done.isCompleted) done.complete(null);
      },
    );
    stream.addListener(listener);
    return done.future;
  }
}
