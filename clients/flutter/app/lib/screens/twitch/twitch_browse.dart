// SPDX-License-Identifier: MPL-2.0
//
// Browse of the "Streams" section (TWI-034, research 06 §1.1, §6.2): the
// grid of the most watched categories (`games/top`) with infinite scroll,
// the live streams of a category (`streams?game_id`, most viewers first)
// with the broadcast language filter (the UI language by default, "All
// languages" in one tap), and the stream menu (watch, open the channel,
// favourite). Helix answers only with a sign-in (DEC-006, research 06
// §1.3: an app token needs a client secret, which a client never has), so
// signed out the tab explains that and offers "Sign in".
//
// Layouts: a list-like single column on a phone, a grid with hover on a
// desktop, rows of focusable tiles for the remote on a TV (focus comes
// back to the tile after the category page closes: the route keeps it).

import 'dart:async';

import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent;
import 'package:pa_haptics/pa_haptics.dart';

import '../../l10n/l10n.dart';
import '../../platform/form_factor.dart';
import '../../services/app_services.dart';
import '../../services/external_links.dart';
import '../../shell/film_route.dart' show FilmOrigin, filmRoute;
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_backend.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_pager.dart';
import '../../twitch/twitch_service.dart';
import '../../widgets/artwork.dart';
import '../../widgets/cards.dart';
import '../../widgets/focusable.dart';
import '../../widgets/long_press_menu.dart';
import '../../widgets/k_waiting.dart';
import 'stream_parts.dart';
import 'twitch_channel_screen.dart';
import 'twitch_follow.dart';
import 'twitch_play.dart';
import 'twitch_widgets.dart';

/// "The list scrolled near its end": the pages above load the next page.
class TwitchScrollEnd extends ChangeNotifier {
  bool _queued = false;
  bool _disposed = false;

  /// Scroll notifications also come during layout: the listeners run
  /// after the frame (once per frame), where they may rebuild.
  void ping() {
    if (_queued || _disposed) return;
    _queued = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!_disposed) notifyListeners();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Pings when [n] is a vertical scroll less than a screen from the end.
  bool onScroll(ScrollNotification n) {
    final m = n.metrics;
    if (m.axis == Axis.vertical && m.extentAfter < m.viewportDimension) {
      ping();
    }
    return false;
  }
}

/// The UI language as a Twitch broadcast language.
String twitchUiLanguage(BuildContext context) =>
    Localizations.localeOf(context).languageCode;

/// What to say when a Helix list could not be loaded.
String twitchListError(AppLocalizations l, Object? e) => switch (e) {
  TwitchUnavailable(reason: TwitchUnavailableReason.network) =>
    l.twitchBrowseOffline,
  // BUG-108: not «no connection» — the renewed sign-in is on its way.
  TwitchUnavailable(reason: TwitchUnavailableReason.awaitingSync) =>
    l.twitchAwaitingSync,
  TwitchUnavailable(
    reason: TwitchUnavailableReason.signedOut || TwitchUnavailableReason.signIn,
  ) =>
    l.twitchSignInNeeded,
  TwitchUnavailable(reason: TwitchUnavailableReason.notConfigured) =>
    l.twitchBrowseUnavailable,
  _ => l.twitchBrowseError,
};

bool _needsSignIn(Object? e) =>
    e is TwitchUnavailable &&
    (e.reason == TwitchUnavailableReason.signedOut ||
        e.reason == TwitchUnavailableReason.signIn ||
        e.reason == TwitchUnavailableReason.awaitingSync);

bool _awaitingSync(Object? e) =>
    e is TwitchUnavailable && e.reason == TwitchUnavailableReason.awaitingSync;

/// Signed out: why the list is not there, and "Sign in" when this build
/// can sign in.
class TwitchBrowseSignIn extends StatelessWidget {
  const TwitchBrowseSignIn({super.key, required this.twitch});

  final TwitchService twitch;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return EmptyState(
      key: const ValueKey('twitch-browse-sign-in'),
      icon: Icons.explore_outlined,
      picture: PaCrescent(size: KDensity.of(context).isTv ? 96 : 120),
      title: l.twitchBrowseTopCategories,
      message: twitch.canSignIn
          ? l.twitchBrowseSignIn
          : l.twitchBrowseUnavailable,
      action: twitch.canSignIn
          ? KButton(
              key: const ValueKey('twitch-browse-sign-in-button'),
              label: l.twitchSignIn,
              icon: Icons.login_rounded,
              primary: true,
              onPressed: () => showTwitchSignIn(context),
            )
          : null,
    );
  }
}

/// The end of a paged list: a spinner while loading, the error with
/// "Retry" (or "Sign in"), else "Show more" while pages remain (the
/// keyboard and remote way to the next page; scrolling loads it too).
class TwitchPagerFooter extends StatelessWidget {
  const TwitchPagerFooter({super.key, required this.pager});

  final TwitchPager<Object?> pager;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final error = pager.error;
    final Widget child;
    if (pager.loading) {
      child = const Center(child: KWaiting(size: 32));
    } else if (error != null) {
      final awaiting = _awaitingSync(error);
      return StreamNote(
        key: ValueKey(
          awaiting ? 'twitch-list-awaiting-sync' : 'twitch-list-error',
        ),
        icon: awaiting ? Icons.devices_rounded : Icons.cloud_off_rounded,
        text: twitchListError(l, error),
        action: _ListAgain(pager: pager),
      );
    } else if (pager.hasMore) {
      child = Center(
        child: KButton(
          key: const ValueKey('twitch-list-more'),
          label: l.twitchBrowseLoadMore,
          icon: Icons.expand_more_rounded,
          onPressed: pager.loadMore,
        ),
      );
    } else {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        12,
        d.pageInsets.right,
        12,
      ),
      child: child,
    );
  }
}

/// What can be done about the error of [pager]: sign in, or try again.
class _ListAgain extends StatelessWidget {
  const _ListAgain({required this.pager, this.primary = false});

  final TwitchPager<Object?> pager;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final awaiting = _awaitingSync(pager.error);
    return _needsSignIn(pager.error)
        ? KButton(
            key: awaiting ? const ValueKey('twitch-list-sign-in-again') : null,
            label: awaiting ? l.twitchSignInAgain : l.twitchSignIn,
            icon: Icons.login_rounded,
            primary: primary,
            onPressed: () async {
              final account = await showTwitchSignIn(context);
              if (account != null) unawaited(pager.loadMore());
            },
          )
        : KButton(
            key: const ValueKey('twitch-list-retry'),
            label: l.commonScreenErrorRetry,
            icon: Icons.refresh_rounded,
            primary: primary,
            onPressed: pager.loadMore,
          );
  }
}

/// The cover of [category].
String? twitchCover(TwitchCategory category) => twitchImage(
  category.boxArtUrl ?? twitchBoxArtTemplate(category.id),
  285,
  380,
);

/// A category: box art (from the image cache), name and place in the top.
class TwitchCategoryCard extends StatelessWidget {
  const TwitchCategoryCard({
    super.key,
    required this.category,
    required this.onTap,
    this.rank,
    this.width,
    this.onHighlight,
  });

  /// The cover is looked at, or no longer: it lights the page (DSN-054).
  final ValueChanged<bool>? onHighlight;

  final TwitchCategory category;
  final VoidCallback onTap;

  /// Place in "Top categories" (1-based); null in search.
  final int? rank;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final r = rank;
    // The page of the category grows out of its cover.
    BuildContext? picture;
    Widget cover() => Artwork(
      url: twitchCover(category),
      seed: 'category-${category.id}',
      style: ArtStyle.poster,
    );
    void open() {
      FilmOrigin.mark(
        picture,
        _originOf(category),
        radius: d.cardRadius,
        art: (_) => cover(),
      );
      onTap();
    }

    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KFocusable(
            onActivate: open,
            onHighlightChange: onHighlight,
            lift: true,
            semanticLabel: category.name,
            builder: (context, focused) {
              picture = context;
              return AspectRatio(aspectRatio: 3 / 4, child: cover());
            },
          ),
          // The line of the focus stays clear of the name.
          SizedBox(height: d.isTv ? 13 : 6),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: open,
            // The art above is the button for screen readers (UI-021).
            excludeFromSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Text(
                    category.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                Text(
                  r == null ? l.twitchCategoryKind : l.twitchCategoryRank(r),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _originOf(TwitchCategory c) => 'twitch-category-${c.id}';

/// The page of [category]; out of its cover when a [TwitchCategoryCard] was
/// activated.
void openTwitchCategory(BuildContext context, TwitchCategory category) =>
    Navigator.of(context).push(
      filmRoute(
        context,
        _originOf(category),
        (_) => TwitchCategoryScreen(category: category),
      ),
    );

/// The page of [channel]. Where [context] (the row, the card or the page the
/// channel was opened from) shows its picture, the page opens out of it and
/// the picture flies to its place there (DSN-054).
void openTwitchChannel(BuildContext context, TwitchChannel channel) {
  final id = 'twitch-channel-${channel.login}';
  if (_personIn(context, channel.login) case (final at, final avatar)?) {
    // The large frame of the lead: all of it opens, the picture is the same
    // on both sides.
    final hero = at.findAncestorWidgetOfExactType<StreamHero>() == null
        ? null
        : _elementOf<StreamHero>(at);
    FilmOrigin.mark(
      at,
      id,
      radius: avatar.size / 2,
      art: (_) => TwitchAvatar(channel: avatar.channel, size: avatar.size),
      within: hero,
      withinRadius: hero == null ? null : 0,
    );
  }
  Navigator.of(
    context,
  ).push(filmRoute(context, id, (_) => TwitchChannelScreen(channel: channel)));
}

BuildContext? _elementOf<T extends Widget>(BuildContext at) {
  BuildContext? found;
  at.visitAncestorElements((e) {
    if (e.widget is T) found = e;
    return found == null;
  });
  return found;
}

/// The picture of [login] under [context] that is on the screen now.
(BuildContext, TwitchAvatar)? _personIn(BuildContext context, String login) {
  if (context is StatefulElement && context.state is NavigatorState) {
    return null; // A page over everything: opened by the player.
  }
  final screen = Offset.zero & MediaQuery.sizeOf(context);
  (BuildContext, TwitchAvatar)? found;
  void look(Element e) {
    if (found != null) return;
    if (e.widget case final TwitchAvatar a when a.channel.login == login) {
      final box = e.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        final at = box.localToGlobal(box.size.center(Offset.zero));
        if (screen.contains(at)) found = (e, a);
      }
      return;
    }
    e.debugVisitOnstageChildren(look);
  }

  look(context as Element);
  return found;
}

/// Grid of fixed-aspect tiles, columns from the minimum tile width.
Widget twitchGrid(
  BuildContext context, {
  required int count,
  required double minItemWidth,
  required double artAspect,
  required Widget Function(int i) item,
  double extra = 0,
}) {
  final d = KDensity.of(context);
  return Padding(
    padding: d.pageSides,
    child: FocusTraversalGroup(
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        clipBehavior: Clip.none,
        padding: EdgeInsets.zero,
        gridDelegate: CardGridDelegate(
          foldGutter: d.foldGutter,
          minItemWidth: minItemWidth,
          crossSpacing: d.gap,
          mainSpacing: d.gap,
          artAspect: artAspect,
          extraHeight:
              cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
              (d.isTv ? 13 : 8) +
              extra,
        ),
        itemCount: count,
        itemBuilder: (_, i) => item(i),
      ),
    ),
  );
}

/// The "Browse" tab: top categories with infinite scroll.
class TwitchBrowseTab extends StatefulWidget {
  const TwitchBrowseTab({
    super.key,
    required this.twitch,
    required this.scrollEnd,
  });

  final TwitchService twitch;
  final TwitchScrollEnd scrollEnd;

  @override
  State<TwitchBrowseTab> createState() => _TwitchBrowseTabState();
}

class _TwitchBrowseTabState extends State<TwitchBrowseTab> {
  TwitchPager<TwitchCategory>? _pager;
  String? _accountId;

  @override
  void initState() {
    super.initState();
    widget.scrollEnd.addListener(_onScrollEnd);
    _sync();
  }

  @override
  void didUpdateWidget(TwitchBrowseTab old) {
    super.didUpdateWidget(old);
    if (!identical(old.scrollEnd, widget.scrollEnd)) {
      old.scrollEnd.removeListener(_onScrollEnd);
      widget.scrollEnd.addListener(_onScrollEnd);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.scrollEnd.removeListener(_onScrollEnd);
    _debounce.dispose();
    _pager?.dispose();
    super.dispose();
  }

  /// A new account (signed in, out or another one) starts the list again.
  void _sync() {
    final id = widget.twitch.account?.userId;
    if (id == _accountId && (_pager != null || id == null)) return;
    _accountId = id;
    _pager?.dispose();
    _pager = null;
    if (id == null) return;
    final twitch = widget.twitch;
    final pager = TwitchPager<TwitchCategory>(
      (cursor) => twitch.topCategories(cursor: cursor),
      keyOf: (c) => c.id,
    )..addListener(_onPager);
    _pager = pager;
    unawaited(pager.loadMore());
  }

  void _onPager() {
    if (mounted) setState(() {});
  }

  void _onScrollEnd() {
    final p = _pager;
    if (p != null && !p.initial && p.error == null) unawaited(p.loadMore());
  }

  /// The cover that is looked at lights the page; at first the top one.
  TwitchCategory? _lamp;
  late final _debounce = Debouncer(const Duration(milliseconds: 200));

  void _look(TwitchCategory c, bool on) {
    if (!on) return;
    _debounce(() {
      if (mounted && c.id != _lamp?.id) setState(() => _lamp = c);
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final pager = _pager;
    if (pager == null) return TwitchBrowseSignIn(twitch: widget.twitch);
    if (pager.initial) {
      if (pager.error case final e?) {
        // Nothing to read at all: the page says it as an empty one does.
        final awaiting = _awaitingSync(e);
        return EmptyState(
          key: ValueKey(
            awaiting ? 'twitch-list-awaiting-sync' : 'twitch-list-error',
          ),
          icon: Icons.cloud_off_rounded,
          picture: PaCrescent(size: d.isTv ? 96 : 120),
          title: l.twitchBrowseTopCategories,
          message: twitchListError(l, e),
          action: _ListAgain(pager: pager, primary: true),
        );
      }
      return StreamShapes(
        key: const ValueKey('twitch-browse-loading'),
        aspect: 3 / 4,
        width: d.isPhone ? 110 : d.posterWidth,
      );
    }
    final items = pager.items;
    if (items.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: d.rowGap),
        child: EmptyState(
          key: const ValueKey('twitch-browse-empty'),
          icon: Icons.explore_outlined,
          picture: PaCrescent(size: d.isTv ? 96 : 120),
          title: l.twitchBrowseEmpty,
          message: l.twitchBrowseEmptyMessage,
        ),
      );
    }
    final lamp = _lamp ?? items.first;
    return StreamLight(
      poster: twitchCover(lamp),
      seed: 'category-${lamp.id}',
      child: Column(
        key: const ValueKey('twitch-browse'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TwitchRowTitle(l.twitchBrowseTopCategories),
          twitchGrid(
            context,
            count: items.length,
            // A phone gets three columns, wider screens as many as fit.
            minItemWidth: d.isPhone ? 100 : d.posterWidth,
            artAspect: 4 / 3,
            item: (i) => TwitchCategoryCard(
              key: ValueKey('twitch-top-category-${items[i].id}'),
              category: items[i],
              rank: i + 1,
              onHighlight: (on) => _look(items[i], on),
              onTap: () => openTwitchCategory(context, items[i]),
            ),
          ),
          TwitchPagerFooter(pager: pager),
        ],
      ),
    );
  }
}

/// Live streams of a category with the language filter (the top of the
/// category page).
class TwitchCategoryStreams extends StatefulWidget {
  const TwitchCategoryStreams({
    super.key,
    required this.category,
    required this.scrollEnd,
  });

  final TwitchCategory category;
  final TwitchScrollEnd scrollEnd;

  @override
  State<TwitchCategoryStreams> createState() => _TwitchCategoryStreamsState();
}

class _TwitchCategoryStreamsState extends State<TwitchCategoryStreams> {
  TwitchService? _twitch;
  TwitchPager<TwitchStream>? _pager;
  String? _accountId;

  /// The language of the list now (null = all); [_uiLanguage] decides the
  /// default.
  String? _language;
  String _uiLanguage = 'en';

  @override
  void initState() {
    super.initState();
    widget.scrollEnd.addListener(_onScrollEnd);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final twitch = Services.of(context).twitch;
    _uiLanguage = twitchUiLanguage(context);
    if (!identical(twitch, _twitch)) {
      _twitch?.removeListener(_onTwitch);
      _twitch = twitch..addListener(_onTwitch);
      _language = twitch.browseLanguage(_uiLanguage);
      _sync(force: true);
    }
  }

  @override
  void dispose() {
    widget.scrollEnd.removeListener(_onScrollEnd);
    _twitch?.removeListener(_onTwitch);
    _pager?.dispose();
    super.dispose();
  }

  void _onTwitch() {
    if (_twitch?.account?.userId != _accountId) {
      setState(() => _sync(force: true));
    }
  }

  void _sync({bool force = false}) {
    final twitch = _twitch!;
    final id = twitch.account?.userId;
    if (!force && id == _accountId) return;
    _accountId = id;
    _pager?.dispose();
    _pager = null;
    if (id == null) return;
    final language = _language;
    final pager = TwitchPager<TwitchStream>(
      (cursor) => twitch.categoryStreams(
        widget.category,
        language: language,
        cursor: cursor,
      ),
      keyOf: (s) => s.userId,
      compare: (a, b) => b.viewers.compareTo(a.viewers),
    )..addListener(_onPager);
    _pager = pager;
    unawaited(pager.loadMore());
  }

  void _onPager() {
    if (mounted) setState(() {});
  }

  void _onScrollEnd() {
    final p = _pager;
    if (p != null && !p.initial && p.error == null) unawaited(p.loadMore());
  }

  Future<void> _setLanguage(String? code) async {
    if (code == _language) return;
    setState(() {
      _language = code;
      _sync(force: true);
    });
    await _twitch!.setBrowseLanguage(code, uiLanguage: _uiLanguage);
  }

  Widget _languages(BuildContext context) {
    final l = context.l10n;
    final ui = _uiLanguage;
    final current = _language;
    return ChipRow(
      children: [
        ChoicePill<String?>(
          key: const ValueKey('twitch-language'),
          name: l.twitchLanguageName,
          icon: Icons.language_rounded,
          value: current,
          choices: [
            (
              value: ui,
              label: twitchLanguageName(ui),
              key: ValueKey('twitch-language-$ui'),
            ),
            (
              value: null,
              label: l.twitchLanguageAll,
              key: const ValueKey('twitch-language-all'),
            ),
            for (final code in twitchBrowseLanguages)
              if (code != ui)
                (
                  value: code,
                  label: twitchLanguageName(code),
                  key: ValueKey('twitch-language-pick-$code'),
                ),
          ],
          onPicked: _setLanguage,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final twitch = _twitch!;
    final pager = _pager;
    final children = <Widget>[];
    if (pager == null) {
      children.add(TwitchBrowseSignIn(twitch: twitch));
    } else {
      children.add(_languages(context));
      final items = pager.items;
      if (pager.initial && pager.error == null) {
        children.add(
          const StreamShapes(key: ValueKey('twitch-category-streams-loading')),
        );
      } else if (pager.isEmpty) {
        final lang = _language;
        children.add(
          StreamNote(
            key: const ValueKey('twitch-category-streams-empty'),
            text: lang == null
                ? l.twitchCategoryNoLive
                : l.twitchCategoryNoLiveInLanguage(twitchLanguageName(lang)),
            action: lang == null
                ? null
                : KButton(
                    key: const ValueKey('twitch-category-streams-all'),
                    label: l.twitchLanguageAll,
                    icon: Icons.public_rounded,
                    onPressed: () => _setLanguage(null),
                  ),
          ),
        );
      } else {
        if (items.isNotEmpty) {
          children.add(
            twitchGrid(
              context,
              count: items.length,
              minItemWidth: d.landscapeWidth,
              artAspect: 9 / 16,
              item: (i) {
                final s = items[i];
                return TwitchLiveCard(
                  key: ValueKey('twitch-category-stream-${s.login}'),
                  stream: s,
                  channel: twitch.channelOf(s.login),
                  width: double.infinity,
                  // Every stream here is of this category: the language
                  // instead, when all languages are listed.
                  showGame: false,
                  language: _language == null ? s.language : null,
                  onTap: () =>
                      playTwitch(context, TwitchPlayTarget.live(s.login)),
                  onChannel: () => openTwitchChannel(
                    context,
                    twitchChannelOfStream(twitch, s),
                  ),
                  onContextMenu: (at) =>
                      showTwitchStreamMenu(context, s, position: at),
                );
              },
            ),
          );
        }
        children.add(TwitchPagerFooter(pager: pager));
      }
    }
    return Column(
      key: const ValueKey('twitch-category-streams'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

enum _StreamAction { watch, channel, favorite, follow, openOnTwitch, copyLink }

/// The menu of a live stream (right click, long press, the menu key or a
/// held OK; UI-063): the card lifts into a live preview (frame, LIVE,
/// rolling viewer count) over the blurred screen; watch, open the channel,
/// add to or remove from favourites, follow (TWI-033), open on Twitch and
/// copy the link.
Future<void> showTwitchStreamMenu(
  BuildContext context,
  TwitchStream stream, {
  required Offset position,
}) async {
  final l = context.l10n;
  final twitch = Services.of(context).twitch;
  final channel = twitchChannelOfStream(twitch, stream);
  final favorite = twitch.isFavorite(stream.login);
  // TWI-033: signed in, the menu also follows on Twitch.
  final signedIn = twitch.account != null;
  final follows = twitch.followsOnTwitch(stream.login) == true;
  // A TV has no browser to open Twitch in.
  final tv = FormFactorScope.of(context) == FormFactor.tv;
  LongPressMenuAction<_StreamAction> entry(
    _StreamAction a,
    Key key,
    IconData icon,
    String label,
  ) => LongPressMenuAction(value: a, key: key, icon: icon, label: label);
  final game = stream.gameName;
  final chosen = await showLongPressMenu<_StreamAction>(
    context,
    label: l.commonCardMenuLabel(stream.displayName),
    origin: position,
    onPreviewTap: () =>
        playTwitch(context, TwitchPlayTarget.live(stream.login)),
    preview: LongPressMenuPreview(
      art: Artwork(
        url: stream.preview(640, 360),
        seed: 'live-${stream.login}',
        style: ArtStyle.backdrop,
      ),
      overlays: [
        Positioned(
          left: 10,
          bottom: 10,
          child: LiveMark(
            word: true,
            viewers: LiveViewerCount(stream: stream, compact: true),
          ),
        ),
      ],
      title: stream.displayName,
      subtitle: [stream.title, ?game].join(' · '),
    ),
    quick: [
      entry(
        _StreamAction.watch,
        const ValueKey('twitch-stream-menu-watch'),
        Icons.play_arrow_rounded,
        l.twitchWatchLive,
      ),
      entry(
        _StreamAction.channel,
        const ValueKey('twitch-stream-menu-channel'),
        Icons.person_outline_rounded,
        l.twitchStreamOpenChannel,
      ),
      entry(
        _StreamAction.favorite,
        const ValueKey('twitch-stream-menu-favorite'),
        favorite ? Icons.star_rounded : Icons.star_outline_rounded,
        favorite ? l.twitchRemoveFavorite : l.twitchAddFavorite,
      ),
      if (signedIn)
        entry(
          _StreamAction.follow,
          const ValueKey('twitch-stream-menu-follow'),
          follows ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          follows ? l.twitchUnfollow : l.twitchFollow,
        ),
    ],
    sections: [
      [
        if (!tv)
          entry(
            _StreamAction.openOnTwitch,
            const ValueKey('twitch-stream-menu-open-on-twitch'),
            Icons.open_in_new_rounded,
            l.twitchOpenOnTwitch,
          ),
        entry(
          _StreamAction.copyLink,
          const ValueKey('twitch-stream-menu-copy-link'),
          Icons.link_rounded,
          l.twitchCopyLink,
        ),
      ],
    ],
  );
  if (chosen == null || !context.mounted) return;
  switch (chosen) {
    case _StreamAction.watch:
      await playTwitch(context, TwitchPlayTarget.live(stream.login));
    case _StreamAction.channel:
      openTwitchChannel(context, channel);
    case _StreamAction.favorite:
      await twitch.toggleFavorite(channel);
    case _StreamAction.follow:
      await followOnTwitch(context, channel, unfollow: follows);
    case _StreamAction.openOnTwitch:
      await openExternalLink(Uri.parse(channel.url));
    case _StreamAction.copyLink:
      await Clipboard.setData(ClipboardData(text: channel.url));
      Haptics.play(HapticEvent.success);
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(l.twitchLinkCopied)));
      }
  }
}

/// The channel of a live stream: the known one (avatar), else what the
/// stream says about it.
TwitchChannel twitchChannelOfStream(TwitchService twitch, TwitchStream s) {
  final c = twitch.channelOf(s.login);
  if (c.userId != null) return c;
  return TwitchChannel(
    login: s.login,
    displayName: s.displayName,
    userId: s.userId,
    avatarUrl: c.avatarUrl,
  );
}
