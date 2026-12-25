// SPDX-License-Identifier: MPL-2.0
//
// The followed channels beside the Streams section (TWI-047) on a computer
// and a tablet: the channels the user follows (or the favourites without a
// sign-in), live ones first by viewers, then the offline ones. A piece of
// glass over the page (DSN-054): folded it holds their pictures, the ones on
// air bright with the red dot, the others stepped back; opened, their names,
// what is on and a rolling viewer count. Folded or open and the width dragged
// at the edge are remembered. A phone has the same people in «Channels».
//
// Live data comes only from the shared LiveStats poll (TWI-044): the rail
// subscribes its channels while it is on screen and makes no Helix
// request of its own. The channel list itself is what Home already loaded
// (`channels/followed`, favourites).

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassLevel, PaMotion;

import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../services/preferences.dart';
import '../../shell/section_active.dart';
import '../../theme/kinolune_theme.dart';
import '../../twitch/live_stats.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_service.dart';
import '../../widgets/focusable.dart';
import '../../widgets/rolling_count.dart';
import '../../widgets/thing_row.dart' show RowButton;
import 'twitch_browse.dart' show openTwitchChannel, showTwitchStreamMenu;
import 'twitch_play.dart';
import 'twitch_widgets.dart';

/// Preference: the rail width in logical pixels.
const twitchRailWidthPref = 'twitch_rail_width';

/// Preference: 'true' while the rail is collapsed to avatars.
const twitchRailCollapsedPref = 'twitch_rail_collapsed';

/// How long the rail takes to open and to fold.
const twitchRailMove = Duration(milliseconds: 260);

const twitchRailMinWidth = 200.0;
const twitchRailMaxWidth = 360.0;
const twitchRailDefaultWidth = 248.0;
const twitchRailCollapsedWidth = 60.0;

/// Channels shown before "Show more", and added by each press.
const twitchRailPage = 10;

/// A channel of the rail with its live stream (null: offline or unknown).
typedef TwitchRailItem = ({TwitchChannel channel, TwitchStream? live});

/// The rail order: live channels by viewers (most first), then the
/// offline ones in the order given (Twitch lists follows that way).
List<TwitchRailItem> twitchRailOrder(Iterable<TwitchRailItem> items) {
  final list = items.toList();
  final live = [
    for (final i in list)
      if (i.live != null) i,
  ]..sort((a, b) => b.live!.viewers.compareTo(a.live!.viewers));
  return [
    ...live,
    for (final i in list)
      if (i.live == null) i,
  ];
}

class TwitchFollowedRail extends StatefulWidget {
  const TwitchFollowedRail({
    super.key,
    required this.channels,
    this.seeds = const {},
    this.following = true,
    this.liveKnown = true,
    this.forceCollapsed = false,
    this.preferences,
    this.onWatch,
    this.onChannel,
    this.onWidth,
  });

  /// How wide the rail stands: the page beside it moves over.
  final ValueChanged<double>? onWidth;

  /// Followed channels (or favourites) in their own order.
  final List<TwitchChannel> channels;

  /// What the screen already knows by login (Home's live list): shown at
  /// once and given to LiveStats as a seed, so no request is made for it
  /// until it ages.
  final Map<String, TwitchStream> seeds;

  /// The list is the follows (true) or the favourites (false): the title.
  final bool following;

  /// Helix is reachable (signed in): without it the rail asks nothing and
  /// shows the channels as they are.
  final bool liveKnown;

  /// A narrow window: avatars only, whatever is remembered.
  final bool forceCollapsed;

  /// Where width and collapsed state are kept; the app's by default.
  final Preferences? preferences;

  /// Opens a live stream; the player by default.
  final void Function(BuildContext context, TwitchStream stream)? onWatch;

  /// Opens a channel page; the channel screen by default.
  final void Function(BuildContext context, TwitchChannel channel)? onChannel;

  @override
  State<TwitchFollowedRail> createState() => _TwitchFollowedRailState();
}

class _TwitchFollowedRailState extends State<TwitchFollowedRail> {
  /// Subscriptions by login while the rail is on screen.
  final _subs = <String, LiveStatsSubscription>{};

  /// The last stream seen by login (kept while unsubscribed).
  final _last = <String, TwitchStream?>{};

  LiveStats? _stats;
  ValueListenable<TickerModeData>? _onScreen;
  bool _sectionActive = true;

  double _width = twitchRailDefaultWidth;

  /// Folded until the user opens it.
  bool _collapsed = true;
  bool _dragging = false;
  int _shown = twitchRailPage;
  Preferences? _prefs;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prefs =
        widget.preferences ??
        context
            .getInheritedWidgetOfExactType<Services>()
            ?.notifier
            ?.preferences;
    if (!identical(prefs, _prefs)) {
      _prefs = prefs;
      unawaited(_load());
    }
    final onScreen = TickerMode.getValuesNotifier(context);
    if (!identical(onScreen, _onScreen)) {
      _onScreen?.removeListener(_onScreenChanged);
      _onScreen = onScreen..addListener(_onScreenChanged);
    }
    final stats = liveStatsOf(context);
    final active = SectionActive.of(context);
    if (!identical(stats, _stats)) {
      _cancelAll();
      _stats = stats;
    }
    _sectionActive = active;
    _sync();
  }

  @override
  void didUpdateWidget(TwitchFollowedRail old) {
    super.didUpdateWidget(old);
    _sync(old: old);
  }

  @override
  void dispose() {
    _onScreen?.removeListener(_onScreenChanged);
    _cancelAll();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = _prefs;
    if (prefs == null) return;
    final width = double.tryParse(await prefs.read(twitchRailWidthPref) ?? '');
    final collapsed = await prefs.read(twitchRailCollapsedPref) != 'false';
    if (!mounted) return;
    setState(() {
      if (width != null) {
        _width = width.clamp(twitchRailMinWidth, twitchRailMaxWidth);
      }
      _collapsed = collapsed;
    });
    _tellWidth();
  }

  double? _told;
  double get _wide => _isCollapsed ? twitchRailCollapsedWidth : _width;

  /// After the frame: the page rebuilds for it.
  void _tellWidth() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || _told == _wide) return;
    _told = _wide;
    widget.onWidth?.call(_wide);
  });

  bool get _isShown => _sectionActive && (_onScreen?.value.enabled ?? true);

  void _onScreenChanged() {
    if (!mounted) return;
    _sync();
  }

  /// Subscribes the channels on screen, drops the others, passes newer
  /// seeds on.
  void _sync({TwitchFollowedRail? old}) {
    final stats = _stats;
    final want = <String, TwitchChannel>{
      if (stats != null && _isShown && widget.liveKnown)
        for (final c in widget.channels)
          // A favourite added by name gets its id from Home's refresh;
          // until then nothing is asked for it.
          if (c.userId case final id? when id.isNotEmpty) c.login: c,
    };
    final oldIds = old == null
        ? null
        : {for (final o in old.channels) o.login: o.userId};
    for (final login in _subs.keys.toList()) {
      final c = want[login];
      // A channel resolved to a user id since: subscribe by the id.
      if (c == null || (oldIds != null && c.userId != oldIds[login])) {
        _cancel(login);
      }
    }
    for (final MapEntry(key: login, value: c) in want.entries) {
      final seed = widget.seeds[login];
      final sub = _subs[login];
      if (sub == null) {
        final s = stats!.subscribe(
          userId: c.userId,
          login: c.login,
          seed: seed,
        );
        s.entry.addListener(_changed);
        _subs[login] = s;
      } else if (seed != null && !identical(seed, old?.seeds[login])) {
        sub.offer(seed);
      }
    }
  }

  void _cancel(String login) {
    final s = _subs.remove(login);
    if (s == null) return;
    _last[login] = _liveFrom(s.entry, _last[login]);
    s.entry.removeListener(_changed);
    s.cancel();
  }

  void _cancelAll() {
    for (final login in _subs.keys.toList()) {
      _cancel(login);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  static TwitchStream? _liveFrom(LiveStatsEntry e, TwitchStream? fallback) =>
      e.value ?? (e.offline ? null : fallback);

  TwitchStream? _liveOf(TwitchChannel c) {
    final fallback = widget.seeds[c.login] ?? _last[c.login];
    final s = _subs[c.login];
    return s == null ? fallback : _liveFrom(s.entry, fallback);
  }

  bool get _isCollapsed => _collapsed || widget.forceCollapsed;

  void _setCollapsed(bool collapsed) {
    setState(() => _collapsed = collapsed);
    _tellWidth();
    unawaited(_prefs?.write(twitchRailCollapsedPref, '$collapsed'));
  }

  void _watch(TwitchStream s) {
    final onWatch = widget.onWatch;
    if (onWatch != null) return onWatch(context, s);
    unawaited(playTwitch(context, TwitchPlayTarget.live(s.login)));
  }

  void _channel(TwitchChannel c) {
    final onChannel = widget.onChannel;
    if (onChannel != null) return onChannel(context, c);
    openTwitchChannel(context, c);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final items = twitchRailOrder([
      for (final c in widget.channels) (channel: c, live: _liveOf(c)),
    ]);
    final collapsed = _isCollapsed;
    final visible = items.take(_shown).toList();
    final more = items.length > visible.length;
    final less = !more && _shown > twitchRailPage;
    final title = widget.following ? l.twitchFollowing : l.twitchFavorites;
    final some = items.any((i) => i.live != null);
    _tellWidth();
    final rows = <Widget>[
      _header(context, title),
      if (items.isEmpty && !collapsed)
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            l.twitchFavoritesEmptyTitle,
            key: const ValueKey('twitch-rail-empty'),
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
      for (final i in visible)
        collapsed
            ? _CollapsedRow(
                key: ValueKey('twitch-rail-${i.channel.login}'),
                item: i,
                dim: some && i.live == null,
                onTap: () => _open(i),
                onContextMenu: (at) => _menu(i, at),
              )
            : _Row(
                key: ValueKey('twitch-rail-${i.channel.login}'),
                item: i,
                dim: some && i.live == null,
                onTap: () => _open(i),
                onContextMenu: (at) => _menu(i, at),
              ),
      if (more || less) _moreButton(context, more: more, collapsed: collapsed),
    ];
    final width = _wide;
    final radius = BorderRadius.circular(twitchRailCollapsedWidth / 2);
    return Semantics(
      container: true,
      label: title,
      child: AnimatedContainer(
        key: const ValueKey('twitch-rail'),
        duration: _dragging
            ? Duration.zero
            : PaMotion.of(context).duration(twitchRailMove),
        curve: Curves.easeOutCubic,
        width: width,
        child: Stack(
          children: [
            // Behind the people, not around them: the focus of a row may
            // reach over the edge of the glass.
            Positioned.fill(
              child: PaGlass(level: PaGlassLevel.regular, borderRadius: radius),
            ),
            ClipRRect(
              borderRadius: radius,
              // As tall as its people, and no taller than the page.
              child: OverflowBox(
                fit: OverflowBoxFit.deferToChild,
                alignment: AlignmentDirectional.topStart,
                minWidth: width,
                maxWidth: width,
                child: FocusTraversalGroup(
                  child: ListView(
                    key: const ValueKey('twitch-rail-list'),
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    children: rows,
                  ),
                ),
              ),
            ),
            if (!collapsed)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: 8,
                child: _resizeHandle(context),
              ),
          ],
        ),
      ),
    );
  }

  void _open(TwitchRailItem i) {
    final live = i.live;
    if (live != null) {
      _watch(live);
    } else {
      _channel(i.channel);
    }
  }

  void _menu(TwitchRailItem i, Offset at) {
    final live = i.live;
    if (live != null && widget.onWatch == null) {
      unawaited(showTwitchStreamMenu(context, live, position: at));
    } else {
      _channel(i.channel);
    }
  }

  Widget _header(BuildContext context, String title) {
    final l = context.l10n;
    if (_isCollapsed) {
      // A narrow window keeps the rail folded.
      if (widget.forceCollapsed) return const SizedBox.shrink();
      return Center(
        child: RowButton(
          key: const ValueKey('twitch-rail-expand'),
          label: l.twitchRailExpand,
          onPressed: () => _setCollapsed(false),
          icon: Icons.keyboard_double_arrow_right_rounded,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(left: 18, right: 10, bottom: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          RowButton(
            key: const ValueKey('twitch-rail-collapse'),
            label: l.twitchRailCollapse,
            onPressed: () => _setCollapsed(true),
            icon: Icons.keyboard_double_arrow_left_rounded,
          ),
        ],
      ),
    );
  }

  Widget _moreButton(
    BuildContext context, {
    required bool more,
    required bool collapsed,
  }) {
    final l = context.l10n;
    final label = more ? l.twitchRailShowMore : l.twitchRailShowLess;
    void onPressed() => setState(
      () => _shown = more ? _shown + twitchRailPage : twitchRailPage,
    );
    final key = ValueKey(more ? 'twitch-rail-more' : 'twitch-rail-less');
    if (collapsed) {
      return Center(
        child: RowButton(
          key: key,
          label: label,
          onPressed: onPressed,
          icon: more ? Icons.expand_more_rounded : Icons.expand_less_rounded,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: KButton(key: key, onPressed: onPressed, label: label),
      ),
    );
  }

  Widget _resizeHandle(BuildContext context) {
    final l = context.l10n;
    return Semantics(
      label: l.twitchRailResize,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        child: GestureDetector(
          key: const ValueKey('twitch-rail-resize'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => setState(() => _dragging = true),
          onHorizontalDragUpdate: (d) => setState(() {
            final dx = Directionality.of(context) == TextDirection.rtl
                ? -d.delta.dx
                : d.delta.dx;
            _width = (_width + dx).clamp(
              twitchRailMinWidth,
              twitchRailMaxWidth,
            );
          }),
          onHorizontalDragEnd: (_) {
            setState(() => _dragging = false);
            _tellWidth();
            unawaited(
              _prefs?.write(twitchRailWidthPref, _width.toStringAsFixed(0)),
            );
          },
        ),
      ),
    );
  }
}

/// "Name · category · viewers" (a tooltip, a screen reader).
String _describe(BuildContext context, TwitchRailItem i) {
  final l = context.l10n;
  final live = i.live;
  if (live == null) return '${i.channel.displayName} · ${l.twitchOffline}';
  final locale = Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en';
  final viewers = l.twitchViewersCount(
    live.viewers,
    formatCount(locale, live.viewers, compact: true),
  );
  return [
    i.channel.displayName,
    if (live.gameName case final g? when g.isNotEmpty) g,
    viewers,
  ].join(' · ');
}

/// Picture, name, category (or "Offline"), rolling viewers.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.item,
    required this.dim,
    required this.onTap,
    required this.onContextMenu,
  });

  final TwitchRailItem item;
  final bool dim;
  final VoidCallback onTap;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final live = item.live;
    final c = item.channel;
    // Grey does not keep its contrast on glass over a bright picture.
    final ink = KColors.textPrimary.withValues(alpha: dim ? .72 : 1);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: KFocusable(
        onActivate: onTap,
        onContextMenu: onContextMenu,
        light: false,
        shadow: false,
        radius: 22,
        focusScale: 1,
        semanticLabel: _describe(context, item),
        builder: (context, active) => AnimatedContainer(
          duration: PaMotion.of(context).duration(KMotion.focus),
          decoration: BoxDecoration(
            color: KColors.overlay(active ? .12 : 0),
            borderRadius: BorderRadius.circular(22),
          ),
          padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
          child: Row(
            children: [
              TwitchAvatar(channel: c, size: 36, live: live != null, dim: dim),
              const SizedBox(width: 10),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        c.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.labelLarge?.copyWith(color: ink),
                      ),
                      Text(
                        live == null
                            ? l.twitchOffline
                            : (live.gameName ?? live.title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.labelSmall?.copyWith(
                          color: KColors.textPrimary.withValues(
                            alpha: dim ? .62 : .78,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (live != null) ...[
                const SizedBox(width: 8),
                ExcludeSemantics(
                  child: RollingCount(
                    key: ValueKey('twitch-rail-viewers-${c.login}'),
                    value: live.viewers,
                    compact: true,
                    style: theme.labelSmall?.copyWith(
                      color: KColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Folded: the picture with the dot; the rest in a tooltip.
class _CollapsedRow extends StatelessWidget {
  const _CollapsedRow({
    super.key,
    required this.item,
    required this.dim,
    required this.onTap,
    required this.onContextMenu,
  });

  final TwitchRailItem item;
  final bool dim;
  final VoidCallback onTap;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final text = _describe(context, item);
    return Tooltip(
      key: ValueKey('twitch-rail-tip-${item.channel.login}'),
      message: text,
      preferBelow: false,
      waitDuration: const Duration(milliseconds: 300),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Center(
          child: KFocusable(
            onActivate: onTap,
            onContextMenu: onContextMenu,
            light: false,
            shadow: false,
            radius: 24,
            semanticLabel: text,
            builder: (context, active) => AnimatedScale(
              scale: active ? 1.1 : 1,
              duration: PaMotion.of(context).duration(KMotion.focus),
              child: TwitchAvatar(
                channel: item.channel,
                size: 40,
                live: item.live != null,
                // Looked at, anybody is bright.
                dim: dim && !active,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
