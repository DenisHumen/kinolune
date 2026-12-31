// SPDX-License-Identifier: MPL-2.0
//
// «Сейчас в эфире» at the top of the app's Home (TWI-046): with the Streams
// module on, the first row of Home is the live streams of the channels the
// user follows on Twitch (signed in) plus the Kinolune favourites, most
// viewers first. Every card shows the live frame, LIVE, the viewer count
// rolling to each new number (TWI-044), the avatar, name, title, category
// and time on air.
//
// Refresh: every N (Settings → Twitch → «Обновлять эфиры на главной»: 30 s,
// 1, 2 or 5 min; 1 min by default), and only while the row is on screen
// and the app is in the foreground: a hidden section, a page pushed over
// Home, the row scrolled away or the app in the background make no Helix
// request. A poll missed while hidden runs as soon as the row shows again.
// One poll is `channels/followed` at most every 10 minutes plus one
// `streams?user_id=…` per 100 channels (the Helix maximum), the official
// API only (ADR-0049); a failure doubles the period up to 10 minutes.
//
// A new frame crossfades over the old one only once it has loaded, so the
// card never blinks (the preview URL carries the fetch time, TWI-043); a
// channel that went offline fades and folds out of the row. No one live, a
// signed-out Helix or the module off: no row at all.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, SliverMultiBoxAdaptorParentData;
import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart' show HapticEvent;

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../services/preferences.dart';
import '../shell/app_shell.dart' show AppShellState, Section;
import '../shell/section_active.dart';
import '../theme/kinolune_theme.dart';
import '../twitch/twitch_backend.dart';
import '../twitch/twitch_models.dart';
import '../twitch/twitch_service.dart';
import '../widgets/artwork.dart';
import '../widgets/artwork_image.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/rolling_count.dart';
import 'twitch/twitch_browse.dart' show openTwitchChannel;
import 'twitch/twitch_live_preview.dart';
import 'twitch/twitch_play.dart' show playTwitch;
import 'twitch/twitch_widgets.dart'
    show LiveBadge, TwitchAvatar, liveViewersIcon, twitchRowHeight;

// ------------------------------------------------------------------ setting

/// Preference key of the refresh period, in seconds.
const homeLiveRefreshKey = 'home_live_refresh_seconds';

/// The choices of «Обновлять эфиры на главной». 30 s is the floor of the
/// Helix rate limits (TWI-044).
const homeLiveRefreshOptions = [
  Duration(seconds: 30),
  Duration(minutes: 1),
  Duration(minutes: 2),
  Duration(minutes: 5),
];

const homeLiveRefreshDefault = Duration(minutes: 1);

/// The longest period after repeated failures.
const homeLiveMaxBackoff = Duration(minutes: 10);

/// How long the list of follows is reused before it is asked again.
const homeLiveFollowsMaxAge = Duration(minutes: 10);

/// Helix `streams` takes at most this many `user_id`s.
const _batch = 100;

/// How long a card that went offline takes to fade and fold away.
const homeLiveLeaveDuration = Duration(milliseconds: 450);

final _refreshOf = Expando<HomeLiveRefresh>('homeLiveRefresh');

/// The refresh period of the row, kept in the preferences.
class HomeLiveRefresh extends ValueNotifier<Duration> {
  HomeLiveRefresh._(this.preferences) : super(homeLiveRefreshDefault) {
    unawaited(_load());
  }

  /// The one setting of [preferences] (the app keeps one for its lifetime).
  factory HomeLiveRefresh.of(Preferences preferences) =>
      _refreshOf[preferences] ??= HomeLiveRefresh._(preferences);

  final Preferences preferences;
  bool _touched = false;

  Future<void> _load() async {
    try {
      final raw = await preferences.read(homeLiveRefreshKey);
      final seconds = int.tryParse(raw ?? '');
      if (_touched || seconds == null) return;
      value = _nearest(Duration(seconds: seconds));
    } on Object catch (e) {
      debugPrint('Home live refresh not read: ${e.runtimeType}');
    }
  }

  static Duration _nearest(Duration d) => homeLiveRefreshOptions.reduce(
    (a, b) => (a - d).abs() <= (b - d).abs() ? a : b,
  );

  Future<void> set(Duration period) async {
    _touched = true;
    value = _nearest(period);
    await preferences.write(homeLiveRefreshKey, '${value.inSeconds}');
  }
}

// --------------------------------------------------------------- controller

final _controllerOf = Expando<HomeLiveController>('homeLive');

/// The live streams of the row and their refresh. One per [TwitchService]
/// for the app's lifetime, so a row built again (Home left and opened)
/// shows the last list at once.
class HomeLiveController extends ChangeNotifier {
  HomeLiveController({
    required this.twitch,
    required this.refresh,
    DateTime Function()? clock,
    bool observeLifecycle = false,
  }) : clock = clock ?? DateTime.now {
    refresh.addListener(_periodChanged);
    _account = twitch.account?.userId;
    twitch.addListener(_twitchChanged);
    if (observeLifecycle) {
      final state = WidgetsBinding.instance.lifecycleState;
      _foreground = state == null || _isForeground(state);
      _lifecycle = _Lifecycle(this);
      WidgetsBinding.instance.addObserver(_lifecycle!);
    }
  }

  /// The app's one controller for [services].
  factory HomeLiveController.of(AppServices services) =>
      _controllerOf[services.twitch] ??= HomeLiveController(
        twitch: services.twitch,
        refresh: HomeLiveRefresh.of(services.preferences),
        clock: services.clock,
        observeLifecycle: true,
      );

  final TwitchService twitch;
  final HomeLiveRefresh refresh;

  /// Stamps streams Helix returned without a fetch time (TWI-043).
  final DateTime Function() clock;

  /// Live now, most viewers first.
  List<TwitchStream> get streams => _streams;
  List<TwitchStream> _streams = const [];

  /// Channels seen in the follows, by login (avatars of the cards).
  TwitchChannel channelOf(String login) =>
      _channels[login] ?? twitch.channelOf(login);
  final _channels = <String, TwitchChannel>{};

  /// The current period: the setting, or longer after failures.
  Duration get period => _period ?? refresh.value;
  Duration? _period;

  /// A poll is planned.
  bool get scheduled => _timer?.isActive ?? false;

  bool _visible = false;
  bool _foreground = true;
  _Lifecycle? _lifecycle;
  Timer? _timer;
  bool _polling = false;

  /// A poll fell due while the row was hidden: it runs on the next show.
  bool _due = true;
  String? _account;

  List<String> _follows = const [];
  String? _followsOf;
  DateTime? _followsAt;

  static bool _isForeground(AppLifecycleState s) =>
      s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  bool get _active => _visible && _foreground;

  /// The row is on screen (true) or not.
  set visible(bool v) {
    if (_visible == v) return;
    _visible = v;
    _wake();
  }

  /// The app came to (true) or left (false) the foreground.
  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    _wake();
  }

  int _rows = 0;

  /// A row shows the list.
  void attach() => _rows++;

  /// A row no longer shows the list. When none does after this frame (not
  /// a row rebuilt in another place of Home), polling stops and the next
  /// show refreshes.
  void detach() {
    _rows--;
    _visible = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_rows > 0) return;
      _timer?.cancel();
      _timer = null;
      _due = true;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _wake() {
    if (!_active) return; // a running timer marks the poll due when it fires
    if (_due && !_polling) {
      unawaited(poll());
    } else if (_timer == null && !_polling) {
      _schedule();
    }
  }

  void _periodChanged() {
    _period = null;
    _timer?.cancel();
    _timer = null;
    // Hidden: the next show plans the new period.
    if (_active && !_polling) _schedule();
  }

  void _twitchChanged() {
    final id = twitch.account?.userId;
    if (id == _account) return;
    // Signed in or out (here or on another own device, TWI-045).
    _account = id;
    _followsAt = null;
    _due = true;
    _timer?.cancel();
    _timer = null;
    _wake();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(period, _fire);
  }

  void _fire() {
    _timer = null;
    if (_active) {
      unawaited(poll());
    } else {
      // Hidden: no request now, one as soon as the row shows.
      _due = true;
    }
  }

  /// Asks Helix now (the timer and a row coming back on screen call it).
  Future<void> poll() async {
    if (_polling) return;
    _polling = true;
    _due = false;
    _timer?.cancel();
    _timer = null;
    try {
      final ids = await _ids();
      final found = <TwitchStream>[];
      for (var i = 0; i < ids.length; i += _batch) {
        final chunk = ids.sublist(i, math.min(i + _batch, ids.length));
        found.addAll(await twitch.backend.liveStreams(chunk));
      }
      final at = clock();
      final unique = <String, TwitchStream>{
        for (final s in found) s.userId: _stamped(s, at),
      };
      _set(sortedByViewers(unique.values));
      _period = null;
    } on TwitchUnavailable catch (e) {
      switch (e.reason) {
        case TwitchUnavailableReason.signedOut ||
            TwitchUnavailableReason.signIn ||
            TwitchUnavailableReason.notConfigured:
          // Helix answers only signed in: no row.
          _set(const []);
          _period = null;
        default:
          _backOff(e);
      }
    } on Object catch (e) {
      _backOff(e);
    } finally {
      _polling = false;
      // Hidden meanwhile: the next show plans the next poll.
      if (_active) _schedule();
    }
  }

  void _backOff(Object e) {
    final doubled = period * 2;
    _period = doubled > homeLiveMaxBackoff ? homeLiveMaxBackoff : doubled;
    debugPrint('Home live: poll failed (${e.runtimeType}), next in $period');
  }

  /// Follows of the signed-in user (reused for [homeLiveFollowsMaxAge]) and
  /// the favourites.
  Future<List<String>> _ids() async {
    final ids = <String>{};
    final account = twitch.account;
    if (account != null) {
      final at = _followsAt;
      final now = clock();
      final fresh =
          _followsOf == account.userId &&
          at != null &&
          now.difference(at) < homeLiveFollowsMaxAge &&
          !now.isBefore(at);
      if (!fresh) {
        try {
          final followed = await twitch.backend.followed();
          for (final c in followed) {
            _channels[c.login] = c;
          }
          _follows = [for (final c in followed) ?c.userId];
          _followsOf = account.userId;
          _followsAt = now;
        } on TwitchUnavailable catch (e) {
          // The favourites still count; the follows of before too.
          debugPrint('Home live: follows not read (${e.reason.name})');
          if (_followsOf != account.userId) _follows = const [];
        }
      }
      ids.addAll(_follows);
    }
    for (final f in twitch.favorites) {
      final id = f.userId ?? twitch.channelOf(f.login).userId;
      if (id != null && id.isNotEmpty) ids.add(id);
    }
    return ids.toList();
  }

  void _set(List<TwitchStream> next) {
    _streams = next;
    notifyListeners();
  }

  static TwitchStream _stamped(TwitchStream s, DateTime at) =>
      s.fetchedAt != null
      ? s
      : TwitchStream(
          userId: s.userId,
          login: s.login,
          displayName: s.displayName,
          title: s.title,
          viewers: s.viewers,
          gameId: s.gameId,
          gameName: s.gameName,
          startedAt: s.startedAt,
          thumbnailUrl: s.thumbnailUrl,
          language: s.language,
          fetchedAt: at,
        );

  @override
  void dispose() {
    _timer?.cancel();
    refresh.removeListener(_periodChanged);
    twitch.removeListener(_twitchChanged);
    if (_lifecycle case final l?) WidgetsBinding.instance.removeObserver(l);
    super.dispose();
  }
}

/// [streams] most viewers first (by name when equal).
List<TwitchStream> sortedByViewers(Iterable<TwitchStream> streams) =>
    streams.toList()..sort((a, b) {
      final c = b.viewers.compareTo(a.viewers);
      return c != 0
          ? c
          : a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });

class _Lifecycle with WidgetsBindingObserver {
  _Lifecycle(this.controller);

  final HomeLiveController controller;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      controller.setForeground(HomeLiveController._isForeground(state));
}

// -------------------------------------------------------------------- shelf

/// The row on Home; nothing while the module is off or no one is live.
class HomeLiveShelf extends StatelessWidget {
  const HomeLiveShelf({
    super.key,
    this.padTop = false,
    this.shownAbove = false,
  });

  /// The streams are the first row of a TV (DSN-065): the shelf only keeps
  /// them fresh and draws nothing.
  final bool shownAbove;

  /// Keep clear of the status bar (the row is the top of the page).
  final bool padTop;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: services.twitchShown,
      builder: (context, on, _) => on
          ? _LiveShelf(
              controller: HomeLiveController.of(services),
              padTop: padTop,
              shownAbove: shownAbove,
            )
          : const SizedBox.shrink(),
    );
  }
}

class _Slot {
  const _Slot(this.stream, {this.leaving = false});

  final TwitchStream stream;
  final bool leaving;
}

class _LiveShelf extends StatefulWidget {
  const _LiveShelf({
    required this.controller,
    required this.padTop,
    required this.shownAbove,
  });

  final bool shownAbove;

  final HomeLiveController controller;
  final bool padTop;

  @override
  State<_LiveShelf> createState() => _LiveShelfState();
}

class _LiveShelfState extends State<_LiveShelf>
    with AutomaticKeepAliveClientMixin {
  List<_Slot> _slots = const [];
  ScrollPosition? _scroll;
  ValueListenable<TickerModeData>? _ticker;
  bool _section = true;
  bool _checkPlanned = false;

  // The row keeps polling only while on screen; keeping its state alive
  // in Home's lazy list keeps the timer and the list across scrolling.
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _slots = [for (final s in widget.controller.streams) _Slot(s)];
    widget.controller
      ..attach()
      ..addListener(_changed);
  }

  @override
  void didUpdateWidget(_LiveShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller
        ..removeListener(_changed)
        ..detach();
      widget.controller
        ..attach()
        ..addListener(_changed);
      _slots = [for (final s in widget.controller.streams) _Slot(s)];
      _planCheck();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _section = SectionActive.of(context);
    final ticker = TickerMode.getValuesNotifier(context);
    if (!identical(ticker, _ticker)) {
      _ticker?.removeListener(_planCheck);
      _ticker = ticker..addListener(_planCheck);
    }
    final scroll = Scrollable.maybeOf(context)?.position;
    if (!identical(scroll, _scroll)) {
      _scroll?.removeListener(_planCheck);
      _scroll = scroll?..addListener(_planCheck);
    }
    _planCheck();
  }

  @override
  void dispose() {
    widget.controller
      ..removeListener(_changed)
      ..detach();
    _ticker?.removeListener(_planCheck);
    _scroll?.removeListener(_planCheck);
    super.dispose();
  }

  /// Visibility is known after layout: check once per frame at most.
  void _planCheck() {
    if (_checkPlanned) return;
    _checkPlanned = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkPlanned = false;
      if (mounted) widget.controller.visible = _onScreen();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _onScreen() {
    if (!_section || !(_ticker?.value.enabled ?? true)) return false;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    // Scrolled out of Home's lazy list, kept alive but not laid out.
    for (RenderObject? r = box; r != null; r = r.parent) {
      final data = r.parentData;
      if (data is SliverMultiBoxAdaptorParentData) {
        if (data.keptAlive) return false;
        break;
      }
    }
    final scroll = _scroll;
    if (scroll == null || !scroll.hasPixels || !scroll.hasViewportDimension) {
      return true;
    }
    try {
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return true;
      // The scroll offset that puts the row's top at the top of the view.
      final top = viewport.getOffsetToReveal(box, 0).offset;
      final height = math.max(box.size.height, 1.0);
      final from = scroll.pixels;
      final to = from + scroll.viewportDimension;
      return top < to && top + height > from;
    } on Object {
      return true;
    }
  }

  bool get _reduceMotion =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  void _changed() {
    if (!mounted) return;
    final next = widget.controller.streams;
    final live = {for (final s in next) s.userId};
    final out = [for (final s in next) _Slot(s)];
    if (!_reduceMotion) {
      // Gone offline: stays where it was while it fades and folds away.
      for (final (i, old) in _slots.indexed) {
        if (live.contains(old.stream.userId)) continue;
        out.insert(math.min(i, out.length), _Slot(old.stream, leaving: true));
      }
    }
    setState(() => _slots = out);
    _planCheck();
  }

  void _gone(String userId) {
    if (!mounted) return;
    setState(
      () => _slots = [
        for (final s in _slots)
          if (!(s.leaving && s.stream.userId == userId)) s,
      ],
    );
    _planCheck();
  }

  void _seeAll(BuildContext context) =>
      context.findAncestorStateOfType<AppShellState>()?.select(Section.twitch);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final slots = _slots;
    if (slots.isEmpty || widget.shownAbove) {
      return const SizedBox(width: double.infinity);
    }
    final d = KDensity.of(context);
    final l = context.l10n;
    final width = d.landscapeWidth;
    final live = slots.where((s) => !s.leaving).length;
    final shell = context.findAncestorStateOfType<AppShellState>();
    return Padding(
      key: const ValueKey('home-live-shelf'),
      padding: EdgeInsets.only(
        // The round profile button of a phone stands in this corner: the row
        // and its «Все» begin under it (DSN-054).
        top: widget.padTop ? d.safeTop(context) + (d.isPhone ? 48 : 0) : 0,
        bottom: d.rowGap,
      ),
      child: MediaRow(
        // On a TV the shelf says how many are on the air (DSN-065).
        title: d.isTv && live > 0
            ? '${l.twitchLiveNow} · $live'
            : l.twitchLiveNow,
        itemCount: slots.length,
        height: twitchRowHeight(
          d,
          MediaQuery.textScalerOf(context),
          extra: d.isTv ? 0 : 4,
        ),
        onSeeAll: shell == null ? null : () => _seeAll(context),
        seeAllTileWidth: width,
        total: live,
        itemBuilder: (context, i) {
          final slot = slots[i];
          final s = slot.stream;
          final card = HomeLiveCard(
            key: ValueKey('home-live-${s.login}'),
            stream: s,
            channel: widget.controller.channelOf(s.login),
            width: width,
            now: widget.controller.clock(),
            onTap: slot.leaving
                ? null
                : () => playTwitch(context, TwitchPlayTarget.live(s.login)),
            onChannel: slot.leaving
                ? null
                : () => openTwitchChannel(
                    context,
                    widget.controller.channelOf(s.login),
                  ),
          );
          if (!slot.leaving) return card;
          return _Leaving(
            key: ValueKey('home-live-leaving-${s.login}'),
            onGone: () => _gone(s.userId),
            child: card,
          );
        },
      ),
    );
  }
}

/// A card of a channel that went offline: fades and folds to no width.
class _Leaving extends StatelessWidget {
  const _Leaving({super.key, required this.onGone, required this.child});

  final VoidCallback onGone;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 1, end: 0),
        duration: homeLiveLeaveDuration,
        curve: Curves.easeInCubic,
        onEnd: onGone,
        builder: (context, t, child) => ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: t,
            child: Opacity(opacity: t, child: child),
          ),
        ),
        child: child,
      ),
    ),
  );
}

// --------------------------------------------------------------------- card

/// `3 h 05 min` / `42 min` on air.
String homeLiveUptime(AppLocalizations l, Duration d) {
  final minutes = math.max(0, d.inMinutes);
  return minutes < 60
      ? l.homeLiveUptimeMinutes(minutes)
      : l.homeLiveUptimeHours(
          minutes ~/ 60,
          (minutes % 60).toString().padLeft(2, '0'),
        );
}

/// A live stream on Home: the frame, LIVE, viewers and time on air over
/// it; avatar, name, title and category below. Tap: watch; long press, the
/// menu key or the caption: the channel page.
class HomeLiveCard extends StatelessWidget {
  const HomeLiveCard({
    super.key,
    required this.stream,
    required this.channel,
    required this.width,
    required this.now,
    this.onTap,
    this.onChannel,
  });

  final TwitchStream stream;
  final TwitchChannel channel;
  final double width;
  final DateTime now;
  final VoidCallback? onTap;
  final VoidCallback? onChannel;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final l = context.l10n;
    final started = stream.startedAt;
    final uptime = started == null
        ? null
        : homeLiveUptime(l, now.difference(started));
    final caption = [stream.title, ?stream.gameName].join(' · ');
    final channelMenu = onChannel;
    final pill = theme.textTheme.labelSmall?.copyWith(
      color: KColors.onArt,
      fontWeight: FontWeight.w600,
    );
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KFocusable(
            haptic: HapticEvent.cardTap,
            onActivate: onTap,
            onContextMenu: channelMenu == null ? null : (_) => channelMenu(),
            semanticLabel: l.homeLiveCardLabel(
              stream.displayName,
              caption,
              formatCount(
                Localizations.localeOf(context).toLanguageTag(),
                stream.viewers,
              ),
            ),
            builder: (context, focused) => AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  LiveFrame(
                    key: ValueKey('home-live-frame-${stream.login}'),
                    url: stream.preview(640, 360),
                    seed: 'live-${stream.login}',
                  ),
                  TwitchLivePreview(login: stream.login, focused: focused),
                  const Positioned(left: 8, top: 8, child: LiveBadge()),
                  // Both pills shrink to fit a narrow card (a TV row).
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 8,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: _Pill(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    liveViewersIcon,
                                    size: 12,
                                    color: pill?.color,
                                  ),
                                  const SizedBox(width: 4),
                                  RollingCount(
                                    key: ValueKey(
                                      'home-live-viewers-${stream.login}',
                                    ),
                                    value: stream.viewers,
                                    compact: true,
                                    style: pill,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (uptime != null) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: AlignmentDirectional.centerEnd,
                              child: _Pill(
                                child: Text(
                                  uptime,
                                  key: ValueKey(
                                    'home-live-uptime-${stream.login}',
                                  ),
                                  maxLines: 1,
                                  style: pill,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: d.isTv ? 8 : 6),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onChannel,
            // The card above is the button for screen readers (UI-021).
            excludeFromSemantics: true,
            child: ExcludeSemantics(
              child: Row(
                children: [
                  TwitchAvatar(
                    channel: channel,
                    size: d.isTv ? 30 : 32,
                    live: true,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          stream.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                        Text(
                          caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A dark pill over the frame.
class _Pill extends StatelessWidget {
  const _Pill({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: KColors.sunken.withValues(alpha: .72),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: child,
    ),
  );
}

/// The live frame of a stream. A new [url] (a newer fetch) is drawn over
/// the old frame and faded in once it has loaded, so the card never shows
/// a gap or a placeholder in between; a frame that fails to load leaves
/// the old one. Reduce Motion: the new frame replaces the old at once,
/// still only once loaded.
class LiveFrame extends StatefulWidget {
  const LiveFrame({
    super.key,
    required this.url,
    required this.seed,
    this.provider,
  });

  final String? url;
  final String seed;

  /// The image of a URL at a decode width; [artworkProvider] by default
  /// (tests give images that load when they say).
  final ImageProvider Function(String url, int? width)? provider;

  @override
  State<LiveFrame> createState() => LiveFrameState();
}

class LiveFrameState extends State<LiveFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: KMotion.crossfadeArt,
  )..addStatusListener(_faded);
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _fade,
    curve: Curves.easeOut,
  );

  /// The frame on screen; [incoming] fades in over it.
  String? shown;
  String? incoming;

  @override
  void initState() {
    super.initState();
    shown = widget.url;
  }

  @override
  void didUpdateWidget(LiveFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    final url = widget.url;
    if (url == shown || url == incoming) return;
    if (shown == null || _plain(url) || _plain(shown)) {
      // Nothing to fade from, or drawn in code (the demo).
      _fade.stop();
      setState(() {
        shown = url;
        incoming = null;
      });
      return;
    }
    _fade
      ..stop()
      ..value = 0;
    setState(() => incoming = url);
  }

  static ImageProvider _artwork(String url, int? width) =>
      artworkProvider(url, width: width);

  static bool _plain(String? url) =>
      url == null || url.isEmpty || url.startsWith(kDemoArtScheme);

  void _faded(AnimationStatus s) {
    if (s != AnimationStatus.completed || !mounted) return;
    setState(() {
      shown = incoming ?? shown;
      incoming = null;
    });
    _fade.value = 0;
  }

  void _loaded(String url) {
    if (!mounted || url != incoming || _fade.isAnimating) return;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce) {
      _fade.value = 1;
      _faded(AnimationStatus.completed);
    } else {
      _fade.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  Widget _image(String? url, {bool next = false}) {
    if (_plain(url)) {
      return Artwork(url: url, seed: widget.seed, style: ArtStyle.backdrop);
    }
    return LayoutBuilder(
      builder: (context, c) => Image(
        key: ValueKey(url),
        image: (widget.provider ?? _artwork)(
          url!,
          decodeWidth(context, c.maxWidth),
        ),
        excludeFromSemantics: true,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        frameBuilder: next
            ? (context, child, frame, sync) {
                if (frame != null || sync) {
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _loaded(url),
                  );
                }
                return child;
              }
            : null,
        errorBuilder: (context, _, _) => next
            ? const SizedBox.shrink()
            : BrandPlaceholder(style: ArtStyle.backdrop),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final next = incoming;
    return Stack(
      fit: StackFit.expand,
      children: [
        KeyedSubtree(
          key: const ValueKey('live-frame-shown'),
          child: _image(shown),
        ),
        if (next != null)
          KeyedSubtree(
            key: const ValueKey('live-frame-incoming'),
            child: FadeTransition(
              opacity: _opacity,
              child: _image(next, next: true),
            ),
          ),
      ],
    );
  }
}
