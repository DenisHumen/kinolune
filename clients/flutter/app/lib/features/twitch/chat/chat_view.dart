// SPDX-License-Identifier: MPL-2.0
//
// The Twitch chat list (TWI-012, research 06 §3.3–3.4).
//
// * Virtualised: a reversed ListView.builder over the controller's ring
//   buffer; only visible lines are built, and a line's widget is reused
//   until its moderation state or the image set changes, so a batch of new
//   lines does not rebuild the old ones.
// * Emotes and badges are images the core downloaded once per key; every
//   use of a key shares one ImageProvider, so Flutter decodes an animated
//   emote once and all its copies play the same frames. "Pause animations"
//   switches tickers off (TickerMode): animated emotes stand still on
//   their current frame and cost no CPU.
// * Name colours are corrected for contrast on the chat background.
// * Scrolled up: the list stays still and a "N new messages" button
//   returns to the newest line.
// * TV density: the body font of the TV tokens (29 px on a 1080p screen),
//   readable from 3 m.
// * TWI-024: lines that mention the user are tinted; a long press (or a
//   right click) on a line opens its actions (mention, block).
// * TWI-049: a reply shows a one-line quote of its parent; a viewer's
//   first message in the channel carries a mark; a tap on a line opens
//   the viewer card; the list holds still while the mouse is over it
//   (setting) and says so; optional time before every line; the same
//   view lists only the mentions (the "Mentions" tab).
// * TWI-052: the quote reads "Replying to @name: text" with emotes, "Reply
//   to you" for the user's own lines; a tap, Enter or OK on it opens the
//   thread (chat_thread.dart), which is this view over the thread's lines.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../../l10n/l10n.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../theme/room.dart' show roomLightest;
import '../../../widgets/focusable.dart';
import '../../../widgets/format.dart' show clockTimeOf;
import '../../../widgets/k_waiting.dart';
import 'chat_controller.dart';
import 'chat_model.dart';
import 'name_color.dart';
import 'sent_bubble.dart' show SentPiece, sentPieces;

/// Where a chat lies on a page that is lit already (the page of the player,
/// a page of its own): it has no ground of its own there, the light of the
/// stream falls through it (DSN-054). Elsewhere it is an even dark plate.
class ChatOnPage extends InheritedWidget {
  const ChatOnPage({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatOnPage>() != null;

  @override
  bool updateShouldNotify(ChatOnPage old) => false;
}

/// Marks a chat that lies on the picture itself, on an even dark shade
/// ([shade]); what is drawn there is held against a white frame (DSN-054).
class ChatOverPicture extends InheritedWidget {
  const ChatOverPicture({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatOverPicture>() != null;

  /// The shade under the whole of the chat: as dark as the quiet words of
  /// the palette need to keep 4.5:1 over white.
  static Color get shade {
    final c = KColors.palette.dark;
    for (var a = .84; a < .96; a += .01) {
      final shade = c.bgBase.withValues(alpha: a);
      final ground = Color.alphaBlend(shade, _white);
      // A little over, for the rounding of the screen.
      if (contrastRatio(Color.alphaBlend(c.textSecondary, ground), ground) >=
          kNameMinContrast + .2) {
        return shade;
      }
    }
    return c.bgBase.withValues(alpha: .96);
  }

  /// [shade] over the brightest frame there is.
  static Color get lightest => Color.alphaBlend(shade, _white);

  static const _white = Color(0xFFFFFFFF); // color-ignore: a white frame

  @override
  bool updateShouldNotify(ChatOverPicture old) => false;
}

/// Sizes and colours of the chat for one density.
@immutable
class ChatStyle {
  const ChatStyle({
    required this.fontSize,
    required this.background,
    required this.text,
    required this.secondary,
    required this.lineGap,
    required this.padding,
    required this.fill,
  });

  factory ChatStyle.of(BuildContext context) {
    final d = KDensity.of(context);
    final c = KColors.palette.dark;
    // 29 px of a 1920 frame on a TV (docs/design/tv-mode.md 10.8).
    final font = d.isTv ? 14.5 : d.type.body;
    final over = ChatOverPicture.of(context);
    final onPage = ChatOnPage.of(context) || over;
    return ChatStyle(
      fontSize: font,
      background: over
          ? ChatOverPicture.lightest
          : onPage
          ? roomLightest
          : c.bgElevated,
      fill: onPage ? c.bgElevated.withValues(alpha: 0) : c.bgElevated,
      text: c.textPrimary,
      secondary: c.textSecondary,
      lineGap: d.isTv ? font * .35 : font * .25,
      padding: EdgeInsets.symmetric(horizontal: d.isTv ? font : font * .75),
    );
  }

  final double fontSize;

  /// What the colours of names are corrected against: the lightest the ground
  /// gets.
  final Color background;

  /// The ground the chat draws itself.
  final Color fill;
  final Color text;
  final Color secondary;
  final double lineGap;
  final EdgeInsets padding;

  /// How much lighter a line that names the user is, and an announcement.
  static const mentionTint = .13, noticeTint = .06;

  /// The ground of a line with [tint].
  Color groundOf(double tint) =>
      Color.alphaBlend(KColors.overlay(tint), background);

  /// [secondary] on a line with a tint.
  Color get quiet => Color.lerp(secondary, text, .5)!;

  /// Emotes are about twice the text height (Twitch: 28 px on 13 px).
  double get emoteHeight => fontSize * 1.9;
  double get badgeSize => fontSize * 1.25;

  TextStyle get body => TextStyle(
    fontFamily: kFontFamily,
    fontFamilyFallback: kFontFallback,
    fontSize: fontSize,
    height: 1.35,
    color: text,
  );
}

/// The chat list of [controller].
class TwitchChatView extends StatefulWidget {
  const TwitchChatView({
    super.key,
    required this.controller,
    this.pauseAnimations = false,
    this.onLineAction,
    this.onLineTap,
    this.onThreadTap,
    this.mentionsOnly = false,
    this.thread,
    this.scrollController,
    this.remote = false,
  });

  /// The list is a stop of the remote, and its arrows read it: a page with
  /// nothing but a chat (BUG-823). Beside a video the arrows are the video's.
  final bool remote;

  final ChatController controller;

  /// Tap on a user's line: the viewer card (TWI-049).
  final void Function(ChatLine line)? onLineTap;

  /// Lists the mentions of the user instead of the whole chat: no pause,
  /// newest at the bottom.
  final bool mentionsOnly;

  /// The quote above a reply: its thread (TWI-052); null: plain text.
  final void Function(ChatLine line)? onThreadTap;

  /// Lists only the thread of this line, without the quotes.
  final ChatLine? thread;

  /// Scrolls the list from outside (the remote in a thread).
  final ScrollController? scrollController;

  /// Long press or right click on a user's line (TWI-024: mention, block).
  final void Function(ChatLine line)? onLineAction;

  /// Animated emotes stand still (setting, or the system's reduce motion).
  final bool pauseAnimations;

  @override
  State<TwitchChatView> createState() => _TwitchChatViewState();
}

/// Distance from the newest line that counts as "scrolled up".
const _pauseOffset = 48.0;

class _TwitchChatViewState extends State<TwitchChatView> {
  late final _scroll = widget.scrollController ?? ScrollController();
  final _providers = <String, ImageProvider>{};
  final _built = Expando<_BuiltLine>();
  NameColors? _names;

  /// For the lighter lines (mentions, announcements).
  NameColors? _tinted;
  ChatStyle? _style;
  double _dpr = 1;

  /// Paused by the mouse over the list (not by a scroll).
  var _hoverPaused = false;

  /// The mentions or the thread, when the view lists only those.
  List<ChatLine> _picked = const [];

  bool get _picks => widget.mentionsOnly || widget.thread != null;

  List<ChatLine> _pick() => switch (widget.thread) {
    final line? => _c.threadOf(line),
    null => _c.mentions.toList(),
  };

  ChatController get _c => widget.controller;

  int get _count => _picks ? _picked.length : _c.length;
  ChatLine _at(int i) => _picks ? _picked[i] : _c[i];

  @override
  void initState() {
    super.initState();
    if (_picks) _picked = _pick();
    _c.addListener(_changed);
    _scroll.addListener(_scrolled);
  }

  @override
  void didUpdateWidget(TwitchChatView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      _c.addListener(_changed);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The lines built so far are built again when the clock changes.
    MediaQuery.alwaysUse24HourFormatOf(context);
    final style = ChatStyle.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (style.fontSize != _style?.fontSize || dpr != _dpr) {
      _providers.clear();
    }
    _style = style;
    _dpr = dpr;
    _names = NameColors(style.background);
    _tinted = NameColors(style.groundOf(ChatStyle.mentionTint));
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    if (widget.scrollController == null) _scroll.dispose();
    if (widget.remote) _read.dispose();
    super.dispose();
  }

  void _changed() => setState(() {
    if (_picks) _picked = _pick();
  });

  void _hover(bool inside) {
    if (_picks || !_c.settings.pauseOnHover) return;
    if (inside) {
      if (_c.following && _c.length > 0) {
        _hoverPaused = true;
        _c.pause();
      }
    } else if (_hoverPaused) {
      _hoverPaused = false;
      final o = _scroll.hasClients ? _scroll.offset : 0;
      if (o <= 1) _c.resume();
    }
  }

  void _scrolled() {
    if (_picks) return;
    final o = _scroll.offset;
    if (o > _pauseOffset) {
      _c.pause();
    } else if (o <= 1 && !_c.following) {
      _c.resume();
    }
  }

  void _toNewest() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _hoverPaused = false;
    _c.resume();
  }

  /// One provider per image key and size: one decode, shared by all uses.
  ImageProvider? _provider(String key, double height) {
    final img = _c.image(key);
    if (img == null) return null;
    return _providers[key] ??= ResizeImage(
      FileImage(File(img.path)),
      height: (height * _dpr).round(),
      policy: ResizeImagePolicy.fit,
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = _style!;
    final l = context.l10n;
    final count = _count;
    Widget list;
    if (count == 0) {
      final waits =
          !_picks &&
          (_c.connection == ChatConnection.connecting ||
              _c.connection == ChatConnection.reconnecting);
      list = Center(
        child: Padding(
          padding: style.padding * 2,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (waits) ...[
                KWaiting(size: style.fontSize * 2.4),
                SizedBox(height: style.fontSize),
              ],
              Text(
                widget.mentionsOnly
                    ? l.twitchChatUxNoMentions
                    : switch (_c.connection) {
                        ChatConnection.connecting => l.twitchChatConnecting,
                        ChatConnection.connected => l.twitchChatWaiting,
                        ChatConnection.reconnecting => l.twitchChatReconnecting,
                        ChatConnection.stopped => l.twitchChatDisconnected,
                      },
                textAlign: TextAlign.center,
                style: style.body.copyWith(color: style.secondary),
              ),
            ],
          ),
        ),
      );
    } else {
      list = ListView.builder(
        controller: _scroll,
        // A thread reads from its first line; the chat from the newest.
        reverse: widget.thread == null,
        // As tall as the thread, up to the room the sheet gives.
        shrinkWrap: widget.thread != null,
        padding: EdgeInsets.symmetric(vertical: style.lineGap),
        itemCount: count,
        findChildIndexCallback: (key) {
          // Lines keep their element (and layout) when new ones arrive.
          final id = (key as ValueKey<String>).value;
          for (var i = 0; i < count && i < 200; i++) {
            if (_at(_index(i, count)).id == id) return i;
          }
          return null;
        },
        itemBuilder: (context, i) => _line(_at(_index(i, count)), style),
      );
      if (!_picks) {
        list = MouseRegion(
          onEnter: (_) => _hover(true),
          onExit: (_) => _hover(false),
          child: list,
        );
      }
    }
    final banner = switch (_c.connection) {
      ChatConnection.reconnecting when count > 0 => l.twitchChatReconnecting,
      ChatConnection.stopped when count > 0 => l.twitchChatDisconnected,
      _ => null,
    };
    final view = ColoredBox(
      color: style.fill,
      child: TickerMode(
        enabled: !widget.pauseAnimations,
        child: Stack(
          children: [
            if (widget.thread == null) Positioned.fill(child: list) else list,
            if (banner != null)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _Banner(text: banner, style: style),
              ),
            if (_c.skipped > 0)
              Positioned(
                top: style.lineGap,
                right: style.padding.right,
                child: _Pill(text: '+${_c.skipped}', style: style),
              ),
            if (!_picks && !_c.following && count > 0)
              Positioned(
                bottom: style.fontSize,
                left: 0,
                right: 0,
                child: Center(
                  // OK on the list does the same.
                  child: ExcludeFocus(
                    excluding: widget.remote,
                    child: _NewMessages(
                      key: const ValueKey('twitch-chat-new-messages'),
                      text: _c.unseen > 0
                          ? l.twitchChatNewMessages(_c.unseen)
                          : l.twitchChatUxPaused,
                      style: style,
                      paused: _c.unseen == 0,
                      onPressed: _toNewest,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (!widget.remote) return view;
    return KFocusable(
      key: const ValueKey('twitch-chat-read'),
      focusNode: _read,
      autofocus: true,
      light: false,
      focusScale: 1,
      builder: (_, _) => view,
    );
  }

  /// Where the list is on its way to.
  double? _to;

  /// Hears the keys before the element turns OK into a press.
  late final _read = FocusNode(
    debugLabel: 'twitch-chat-read',
    onKeyEvent: _onRemote,
  );

  /// Up to the older lines, Down to the newer ones; OK and Back to the newest.
  /// At the oldest line Up goes on to the buttons over the list, Left and
  /// Right go there from anywhere.
  KeyEventResult _onRemote(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final on = FocusManager.instance.primaryFocus;
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight) {
      return on?.focusInDirection(TraversalDirection.up) ?? false
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (_count == 0 || !_scroll.hasClients) return KeyEventResult.ignored;
    final at = _scroll.position;
    final away = at.pixels > 1;
    final ok =
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA;
    final back =
        k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.browserBack ||
        k == LogicalKeyboardKey.gameButtonB;
    if (ok || back) {
      if (!away) return KeyEventResult.ignored;
      _to = null;
      _toNewest();
      return KeyEventResult.handled;
    }
    final older = k == LogicalKeyboardKey.arrowUp;
    if (!older && k != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    if (older && at.pixels >= at.maxScrollExtent - 1) {
      // A held arrow stops at the oldest line; the next press goes on.
      return e is KeyRepeatEvent
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (e is KeyRepeatEvent) {
      // Held: an even run. A move begun anew at every repeat stood still.
      _to = null;
      final run = at.viewportDimension * .06;
      _scroll.jumpTo(
        (at.pixels + (older ? run : -run)).clamp(0.0, at.maxScrollExtent),
      );
      return KeyEventResult.handled;
    }
    final step = at.viewportDimension * .4;
    final to = ((_to ?? at.pixels) + (older ? step : -step)).clamp(
      0.0,
      at.maxScrollExtent,
    );
    if (_to == to) return KeyEventResult.handled;
    _to = to;
    if (PaMotion.of(context).reduceMotion) {
      _scroll.jumpTo(to);
      _to = null;
    } else {
      unawaited(
        _scroll
            .animateTo(to, duration: KMotion.focus, curve: Curves.easeOut)
            .whenComplete(() {
              if (_to == to) _to = null;
            }),
      );
    }
    return KeyEventResult.handled;
  }

  int _index(int i, int count) => widget.thread == null ? count - 1 - i : i;

  ChatLine? _parent(ChatLine line) {
    final id = line.replyParentId;
    return id == null ? null : _c.lineById(id);
  }

  Widget _line(ChatLine line, ChatStyle style) {
    final times = _c.settings.showTimestamps;
    final parentFate = _parent(line)?.fate;
    final built = _built[line];
    if (built != null &&
        built.fate == line.fate &&
        built.parentFate == parentFate &&
        built.images == _c.imagesVersion &&
        built.times == times &&
        identical(built.style, style)) {
      return built.widget;
    }
    Widget content = Padding(
      padding: style.padding.add(
        EdgeInsets.symmetric(vertical: style.lineGap / 2),
      ),
      child: line.kind == ChatLineKind.system
          ? _systemLine(line, style)
          : _messageLine(line, style, times),
    );
    if (line.kind == ChatLineKind.message && line.login.isNotEmpty) {
      void action() => widget.onLineAction?.call(line);
      final tap = widget.onLineTap;
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap == null ? null : () => tap(line),
        onLongPress: action,
        onSecondaryTap: action,
        child: content,
      );
    }
    final w = KeyedSubtree(key: ValueKey(line.id), child: content);
    _built[line] = _BuiltLine(
      w,
      line.fate,
      parentFate,
      _c.imagesVersion,
      style,
      times,
    );
    return w;
  }

  Widget _systemLine(ChatLine line, ChatStyle style) {
    final l = context.l10n;
    final text = switch (line.system!) {
      ChatClearedText() => l.twitchChatCleared,
      UserTimedOutText(:final login, :final seconds) => l.twitchChatTimedOut(
        login,
        seconds,
      ),
      UserBannedText(:final login) => l.twitchChatBanned(login),
      ServerNoticeText(:final text) => text,
    };
    return Text(
      text,
      style: style.body.copyWith(
        color: style.secondary,
        fontStyle: FontStyle.italic,
      ),
    );
  }

  Widget _messageLine(ChatLine line, ChatStyle style, bool times) {
    final l = context.l10n;
    final removed = line.fate != ChatLineFate.shown;
    final notice = line.noticeText;
    final mention = line.mention && !removed;
    final first = line.firstMessage && !removed;
    final tinted = notice != null || line.highlighted || mention || first;
    final nameColor = (tinted ? _tinted : _names)!.of(line.color, line.login);
    final secondary = tinted ? style.quiet : style.secondary;
    final time = times ? chatTime(context, line.timeMs) : null;
    final spans = <InlineSpan>[
      if (time != null)
        TextSpan(
          text: '$time ',
          style: TextStyle(
            color: secondary,
            fontSize: style.fontSize * .8,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      for (final b in line.badges)
        if (_badge(b, style) case final w?)
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: EdgeInsetsDirectional.only(end: style.fontSize * .25),
              child: w,
            ),
          ),
      TextSpan(
        text: line.shownName,
        style: TextStyle(color: nameColor, fontWeight: FontWeight.w700),
      ),
      TextSpan(text: line.isAction ? ' ' : ': '),
    ];
    if (removed) {
      spans.add(
        TextSpan(
          text: l.twitchChatMessageDeleted,
          style: TextStyle(color: secondary, fontStyle: FontStyle.italic),
        ),
      );
    } else {
      final bodyStyle = line.isAction
          ? TextStyle(color: nameColor, fontStyle: FontStyle.italic)
          : null;
      // Images of the emote just drawn and its zero-width overlays
      // (TWI-023): they share one place, overlays on top.
      List<Widget>? group;
      for (final f in line.fragments) {
        final key = f.emoteKey;
        final provider = key == null ? null : _provider(key, style.emoteHeight);
        if (provider == null) {
          // An overlay whose image is not here yet: its code after a space.
          final text = f.overlay ? ' ${f.text}' : f.text;
          spans.add(TextSpan(text: text, style: bodyStyle));
          group = null;
          continue;
        }
        final image = Image(
          image: provider,
          height: style.emoteHeight,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          semanticLabel: f.text,
          excludeFromSemantics: false,
        );
        final base = group;
        if (f.overlay && base != null) {
          base.add(image);
          spans[spans.length - 1] = WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: List.of(base),
            ),
          );
        } else {
          group = [image];
          spans.add(
            WidgetSpan(alignment: PlaceholderAlignment.middle, child: image),
          );
        }
      }
    }
    Widget body = Text.rich(TextSpan(children: spans), style: style.body);
    final quote = line.isReply && widget.thread == null
        ? _quote(line, style, secondary)
        : null;
    if (tinted || quote != null) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (first)
            Padding(
              padding: EdgeInsets.only(bottom: style.lineGap / 2),
              child: Text(
                l.twitchChatUxFirstMessage,
                key: const ValueKey('twitch-chat-first-message'),
                style: style.body.copyWith(
                  color: secondary,
                  fontSize: style.fontSize * .8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (notice != null)
            Text(
              notice,
              style: style.body.copyWith(fontWeight: FontWeight.w600),
            ),
          ?quote,
          body,
        ],
      );
      if (tinted) {
        // A lighter place of the chat with a bar at its start: bright for a
        // mention of the user, quiet for announcements and first messages.
        // No colour: the names have theirs (DSN-054).
        body = DecoratedBox(
          key: mention ? const ValueKey('twitch-chat-mention') : null,
          decoration: BoxDecoration(
            color: KColors.overlay(
              mention ? ChatStyle.mentionTint : ChatStyle.noticeTint,
            ),
            borderRadius: BorderRadius.circular(style.fontSize * .5),
          ),
          child: Stack(
            children: [
              PositionedDirectional(
                start: style.fontSize * .28,
                top: style.fontSize * .45,
                bottom: style.fontSize * .45,
                width: 3,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: KColors.overlay(mention ? .92 : .34),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  style.fontSize * .75,
                  style.lineGap,
                  style.fontSize * .5,
                  style.lineGap,
                ),
                child: body,
              ),
            ],
          ),
        );
      }
    }
    return body;
  }

  /// One line above a reply: `Replying to @Parent: text of the parent`, cut
  /// at the width of the chat; a tap opens the thread. The text comes from
  /// the parent on screen, else from Twitch's quote.
  Widget _quote(ChatLine line, ChatStyle style, Color secondary) {
    final l = context.l10n;
    final parent = _parent(line);
    final name = parent != null
        ? (parent.displayName.isEmpty ? parent.login : parent.displayName)
        : (line.replyTo ?? line.replyParentLogin ?? '');
    final title = line.repliesTo(_c.feed.ownLogin)
        ? l.twitchChatReplyToYou
        : l.twitchChatReplyingTo(name);
    final emote = style.fontSize * 1.2;
    final small = style.body.copyWith(
      color: secondary,
      fontSize: style.fontSize * .85,
    );
    final body = <InlineSpan>[
      if (parent != null && parent.fate != ChatLineFate.shown)
        TextSpan(
          text: l.twitchChatMessageDeleted,
          style: const TextStyle(fontStyle: FontStyle.italic),
        )
      else
        for (final p in _quoted(parent, line.replyParentBody ?? '', style))
          if (p.image case final image?)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Image(
                image: image,
                height: emote,
                gaplessPlayback: true,
                semanticLabel: p.text,
              ),
            )
          else
            TextSpan(text: p.text),
    ];
    Widget quote(bool focused) => DecoratedBox(
      decoration: BoxDecoration(
        color: focused ? KColors.overlay(.16) : null,
        borderRadius: BorderRadius.circular(style.fontSize * .3),
      ),
      child: Row(
        children: [
          Icon(
            Icons.subdirectory_arrow_right_rounded,
            size: style.fontSize,
            color: secondary,
          ),
          SizedBox(width: style.fontSize * .25),
          Flexible(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (body.isNotEmpty) const TextSpan(text: ': '),
                  ...body,
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: small,
            ),
          ),
        ],
      ),
    );
    final open = widget.onThreadTap;
    return Padding(
      key: const ValueKey('twitch-chat-reply-quote'),
      padding: EdgeInsets.only(bottom: style.lineGap / 2),
      child: open == null
          ? quote(false)
          : KFocusable(
              onActivate: () => open(line),
              light: false,
              shadow: false,
              focusScale: 1,
              radius: style.fontSize * .3,
              builder: (_, focused) => quote(focused),
            ),
    );
  }

  /// The quoted text with its emotes: those of the [parent] still kept, or
  /// the channel's emotes found in Twitch's plain [body].
  List<SentPiece> _quoted(ChatLine? parent, String body, ChatStyle style) {
    ImageProvider? image(String key) => _provider(key, style.emoteHeight);
    if (parent == null) return sentPieces(body, _c.feed.emotes, image);
    return [
      for (final f in parent.fragments)
        if (f.emoteKey case final key? when image(key) != null)
          SentPiece.emote(f.text, image(key)!)
        else
          SentPiece.text(f.text),
    ];
  }

  Widget? _badge(ChatBadge b, ChatStyle style) {
    final size = style.badgeSize;
    final provider = b.imageKey.isEmpty ? null : _provider(b.imageKey, size);
    if (provider != null) {
      return Image(
        image: provider,
        width: size,
        height: size,
        semanticLabel: b.title.isEmpty ? null : b.title,
      );
    }
    final mark = _marks[b.setId];
    if (mark == null) return null;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Color(mark.$1),
        borderRadius: BorderRadius.circular(size * .2),
      ),
      child: Icon(mark.$2, size: size * .75, color: KColors.onArt),
    );
  }
}

/// Marks for badges without an image (anonymous chat): colour and icon.
const _marks = <String, (int, IconData)>{
  'broadcaster': (0xFFE91916, Icons.videocam_rounded),
  'moderator': (0xFF00AD03, Icons.shield_rounded),
  'vip': (0xFFE005B9, Icons.diamond_rounded),
  'subscriber': (0xFF8205B4, Icons.star_rounded),
  'founder': (0xFF8205B4, Icons.star_outline_rounded),
  'partner': (0xFF9146FF, Icons.verified_rounded),
  'staff': (0xFF2D2D2D, Icons.build_rounded),
};

/// A line's server time in local time, as the clock of this device shows it;
/// null when unknown.
String? chatTime(BuildContext context, int? ms) => ms == null || ms <= 0
    ? null
    : clockTimeOf(context, DateTime.fromMillisecondsSinceEpoch(ms));

class _BuiltLine {
  _BuiltLine(
    this.widget,
    this.fate,
    this.parentFate,
    this.images,
    this.style,
    this.times,
  );
  final Widget widget;
  final ChatLineFate fate;

  /// Of the line it answers: a deleted one is not quoted.
  final ChatLineFate? parentFate;
  final int images;
  final ChatStyle style;
  final bool times;
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.style});
  final String text;
  final ChatStyle style;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: KColors.scrimStrong,
    child: Padding(
      padding: style.padding.add(EdgeInsets.symmetric(vertical: style.lineGap)),
      child: Text(text, style: style.body.copyWith(color: style.secondary)),
    ),
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.style});
  final String text;
  final ChatStyle style;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: KColors.overlay(.14),
      borderRadius: BorderRadius.circular(style.fontSize),
    ),
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: style.fontSize * .6,
        vertical: style.fontSize * .2,
      ),
      child: Text(
        text,
        style: style.body.copyWith(
          color: style.secondary,
          fontSize: style.fontSize * .85,
        ),
      ),
    ),
  );
}

class _NewMessages extends StatelessWidget {
  const _NewMessages({
    super.key,
    required this.text,
    required this.style,
    required this.onPressed,
    this.paused = false,
  });
  final String text;
  final ChatStyle style;
  final VoidCallback onPressed;

  /// Nothing new yet: "Chat paused" with a pause mark.
  final bool paused;

  @override
  Widget build(BuildContext context) => KFocusable(
    onActivate: onPressed,
    radius: 999,
    light: false,
    semanticLabel: text,
    builder: (context, active) => DecoratedBox(
      decoration: BoxDecoration(
        color: KColors.focusFill,
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: KColors.sunken.withValues(alpha: .4),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: style.fontSize,
          vertical: style.fontSize * .5,
        ),
        child: ExcludeSemantics(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                paused ? Icons.pause_rounded : Icons.arrow_downward_rounded,
                size: style.fontSize * 1.15,
                color: KColors.focusLabel,
              ),
              SizedBox(width: style.fontSize * .4),
              Flexible(
                child: Text(
                  text,
                  style: style.body.copyWith(
                    height: 1.2,
                    color: KColors.focusLabel,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
