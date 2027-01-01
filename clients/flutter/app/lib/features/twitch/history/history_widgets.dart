// SPDX-License-Identifier: MPL-2.0
//
// What the pages of the chat history share (TWI-053): a row for the finger,
// the mouse, the keyboard and the remote, a line of the chat in it, and the
// line «channel · day» that stands between the days.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../../integration/player.dart' show ScrollFade;
import '../../../l10n/l10n.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_history.dart';
import '../../../screens/titled_page.dart';
import '../../../screens/twitch/stream_parts.dart' show RowShapes;
import '../../../widgets/cards.dart' show EmptyState;
import '../../../widgets/empty_art.dart';
import '../../../widgets/focusable.dart';
import '../../../widgets/named_field.dart';
import '../../../widgets/thing_row.dart' show rowDetailStyle;
import '../chat/chat_view.dart' show chatTime;

/// Lines of text wider than this are hard to read.
const kHistoryWidth = 860.0;

/// Lines asked for at a time.
const kHistoryPage = 60;

/// This many rows before the end the next page is asked for.
const kHistoryAhead = 8;

/// The wait after a key before a search starts.
const _typing = Duration(milliseconds: 250);

/// What a row of a list has around its text, for the plaque of the focus.
const _rowInset = 12.0;

/// Around a list whose rows have [_rowInset] of their own on each side.
EdgeInsets historyListPadding(BuildContext context) {
  final d = KDensity.of(context);
  return EdgeInsets.fromLTRB(
    d.pageInsets.left - _rowInset,
    0,
    d.pageInsets.right - _rowInset,
    d.bottomOf(context),
  );
}

/// How often an open page asks whether the history changed.
const kHistoryPoll = Duration(seconds: 2);

/// Calls [historyChanged] when the history of the page changed: a message
/// came, or another device sent or deleted something. Also while the page
/// shows an older state because reading failed.
mixin HistoryWatch<T extends StatefulWidget> on State<T> {
  Timer? _poll;
  int? _seen;

  TwitchHistory get history;
  void historyChanged();

  /// The page shows the history of [revision], asked for before it was
  /// read: what came meanwhile is news. Null: it could not be read.
  void watchHistory(int? revision) {
    _seen = revision;
    _poll ??= Timer.periodic(kHistoryPoll, (_) {
      if (!TickerMode.valuesOf(context).enabled) return;
      final now = history.revision;
      if (now == _seen) return;
      _seen = now;
      historyChanged();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}

/// The local day of a line.
DateTime historyDay(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  return DateTime(t.year, t.month, t.day);
}

/// Lines of one channel and day.
class HistoryGroup {
  HistoryGroup(this.channel, this.day);
  final String channel;
  final DateTime day;
  final lines = <CoreHistoryLine>[];
}

/// [lines] (the newest first) by day and channel, in the order they come.
List<HistoryGroup> groupHistory(List<CoreHistoryLine> lines) {
  final by = <(DateTime, String), HistoryGroup>{};
  for (final l in lines) {
    final day = historyDay(l.tsMs);
    (by[(day, l.channel)] ??= HistoryGroup(l.channel, day)).lines.add(l);
  }
  return by.values.toList();
}

/// «river_stream · 20 December 2026» above the lines of a channel and day.
class HistoryDayHeader extends StatelessWidget {
  const HistoryDayHeader({super.key, required this.channel, required this.day});

  final String channel;
  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final date = DateFormat.yMMMMd(
      Localizations.localeOf(context).toLanguageTag(),
    ).format(day);
    return Semantics(
      header: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, d.isTv ? 20 : 16, 12, 6),
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: channel,
                style: TextStyle(
                  color: KColors.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TextSpan(text: ' · $date'),
            ],
          ),
          style: rowDetailStyle(context),
        ),
      ),
    );
  }
}

/// A flat row of a list, the same as in Files and Sources: the light plaque under the remote's focus, a soft
/// highlight under the pointer and the keyboard, as in Settings.
class HistoryRow extends StatelessWidget {
  const HistoryRow({
    super.key,
    required this.label,
    required this.onActivate,
    required this.builder,
    this.autofocus = false,
  });

  /// What a screen reader says.
  final String label;
  final VoidCallback onActivate;
  final bool autofocus;

  /// [ink]: the colour of everything on the plaque; null: the usual ones.
  final Widget Function(BuildContext context, Color? ink) builder;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return KFocusable(
      onActivate: onActivate,
      onContextMenu: (_) => onActivate(),
      autofocus: autofocus,
      semanticLabel: label,
      focusScale: 1,
      light: false,
      shadow: false,
      // On a TV the white plaque is the focus, a line round it is too much.
      frame: !d.isTv,
      radius: d.controlRadius,
      builder: (context, focused) {
        final plaque = focused && d.isTv;
        return AnimatedContainer(
          duration: PaMotion.of(context).duration(KMotion.focus),
          padding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: d.isTv ? 10 : 8,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(d.controlRadius),
            color: plaque
                ? KColors.focusFill
                : focused
                ? KColors.overlay(.09)
                : KColors.overlay(0),
          ),
          child: ExcludeSemantics(
            child: builder(context, plaque ? KColors.focusLabel : null),
          ),
        );
      },
    );
  }
}

/// A page of the history (DSN-054): a name with its quiet actions, the
/// search, and the words straight on the page. The list melts under the
/// search instead of being cut there.
class HistoryPage extends StatelessWidget {
  const HistoryPage({
    super.key,
    required this.title,
    this.lead,
    this.actions = const [],
    this.search,
    required this.body,
  });

  final String title;
  final Widget? lead;
  final List<Widget> actions;
  final Widget? search;
  final Widget body;

  @override
  Widget build(BuildContext context) => TitledPage(
    title: title,
    lead: lead,
    actions: actions,
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?search,
        Expanded(child: body),
      ],
    ),
  );
}

/// The list of a [HistoryPage].
class HistoryList extends StatelessWidget {
  const HistoryList({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ScrollFade(extent: 24, child: child);
}

/// Keeps every row of a list on its element when others come above it: the
/// focus of a remote or keyboard stays where it was. The rows' [keys] must
/// be the keys of the outermost widgets the list builds.
int? Function(Key) historyRowFinder(List<Key?> keys) {
  Map<Key, int>? places;
  return (key) => (places ??= {for (final (i, k) in keys.indexed) ?k: i})[key];
}

/// The text of a line without emote images.
String historyText(AppLocalizations l, CoreHistoryLine line) => line.deleted
    ? l.twitchChatMessageDeleted
    : line.fragments.map((f) => f.text).join();

/// The name of the author as it is shown.
String historyName(CoreHistoryLine line) =>
    line.displayName.isEmpty ? line.login : line.displayName;

/// Whom and what [line] answers; null: nobody.
String? historyReply(AppLocalizations l, CoreHistoryLine line) {
  final reply = line.replyName ?? line.replyLogin;
  if (reply == null) return null;
  final quote = line.replyText ?? '';
  final to = l.twitchChatReplyingTo(reply);
  return quote.isEmpty ? to : '$to: $quote';
}

/// One message: who, what, when, and the quote it answers.
class HistoryLineView extends StatelessWidget {
  const HistoryLineView({
    super.key,
    required this.line,
    required this.history,
    this.ink,
  });

  final CoreHistoryLine line;
  final TwitchHistory history;
  final Color? ink;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final size = d.type.body;
    final small = rowDetailStyle(context)
        ?.copyWith(color: ink ?? KColors.textSecondary);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (historyReply(l, line) case final reply?)
                Text(
                  reply,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: small,
                ),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: historyName(line),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color:
                            ink ??
                            (line.own
                                ? KColors.accentSoft
                                : KColors.textPrimary),
                      ),
                    ),
                    const TextSpan(text: '  '),
                    if (line.deleted)
                      TextSpan(
                        text: l.twitchChatMessageDeleted,
                        style: TextStyle(
                          fontStyle: FontStyle.italic,
                          color: ink ?? KColors.textSecondary,
                        ),
                      )
                    else
                      for (final f in line.fragments)
                        if (f.emoteKey case final key?)
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: HistoryEmote(
                              history: history,
                              id: key,
                              code: f.text,
                              size: size * 1.6,
                              style: TextStyle(
                                fontSize: size,
                                height: 1.4,
                                color: ink ?? KColors.textPrimary,
                              ),
                            ),
                          )
                        else
                          TextSpan(
                            text: f.text,
                            style: line.isAction
                                ? const TextStyle(fontStyle: FontStyle.italic)
                                : null,
                          ),
                  ],
                ),
                style: TextStyle(
                  fontSize: size,
                  height: 1.4,
                  color: ink ?? KColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(chatTime(context, line.tsMs) ?? '', style: small),
        ),
      ],
    );
  }
}

/// A line of a list; opens what can be done with it.
class HistoryLineRow extends StatelessWidget {
  HistoryLineRow({
    required this.line,
    required this.history,
    required this.onActivate,
    this.autofocus = false,
  }) : super(key: ValueKey('twitch-history-line-${line.id}'));

  final CoreHistoryLine line;
  final TwitchHistory history;
  final VoidCallback onActivate;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => HistoryRow(
    label: [
      historyName(line),
      ?historyReply(context.l10n, line),
      historyText(context.l10n, line),
      ?chatTime(context, line.tsMs),
    ].join(', '),
    autofocus: autofocus,
    onActivate: onActivate,
    builder: (context, ink) =>
        HistoryLineView(line: line, history: history, ink: ink),
  );
}

/// The picture of an emote, its code while there is none.
class HistoryEmote extends StatefulWidget {
  const HistoryEmote({
    super.key,
    required this.history,
    required this.id,
    required this.code,
    required this.size,
    required this.style,
  });

  final TwitchHistory history;
  final String id;
  final String code;
  final double size;

  /// Of the code, like the words around it: a [WidgetSpan] does not hand
  /// its style down.
  final TextStyle style;

  @override
  State<HistoryEmote> createState() => _HistoryEmoteState();
}

class _HistoryEmoteState extends State<HistoryEmote> {
  CoreChatImage? _image;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(HistoryEmote old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) unawaited(_load());
  }

  Future<void> _load() async {
    final id = widget.id;
    try {
      final image = await widget.history.image(id);
      if (mounted && id == widget.id) setState(() => _image = image);
    } catch (e) {
      debugPrint('Chat history: no emote $id: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    // The line around it is enlarged already, this with it.
    final text = Text(
      widget.code,
      style: widget.style,
      textScaler: TextScaler.noScaling,
    );
    final image = _image;
    if (image == null) return text;
    return Image.file(
      File(image.path),
      height: widget.size,
      semanticLabel: widget.code,
      errorBuilder: (_, _, _) => text,
    );
  }
}

/// A page's content no wider than a comfortable line of text.
class HistoryWidth extends StatelessWidget {
  const HistoryWidth({super.key, this.rows = false, required this.child});
  final Widget child;

  /// A row of [historyListPadding]: its text is as wide as what is above the
  /// list, its plaque stands out on both sides.
  final bool rows;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.topStart,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: kHistoryWidth + (rows ? 2 * _rowInset : 0),
      ),
      child: child,
    ),
  );
}

/// The search field above a list: Esc clears it, «down» of a remote or
/// keyboard goes on to the list.
class HistorySearchField extends StatefulWidget {
  const HistorySearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String hint;

  /// The trimmed text, a moment after the last key.
  final ValueChanged<String> onChanged;

  @override
  State<HistorySearchField> createState() => _HistorySearchFieldState();
}

class _HistorySearchFieldState extends State<HistorySearchField> {
  final _focus = FocusNode(debugLabel: 'twitch-history-search');
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String q) {
    _debounce?.cancel();
    _debounce = Timer(_typing, () => widget.onChanged(q.trim()));
  }

  void _now(String q) {
    _debounce?.cancel();
    widget.onChanged(q.trim());
  }

  void _clear() {
    widget.controller.clear();
    _now('');
    _focus.requestFocus();
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || !_focus.hasFocus) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        widget.controller.text.isNotEmpty) {
      _clear();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      // The field would move the caret.
      _focus.focusInDirection(TraversalDirection.down);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        8,
        d.pageInsets.right,
        12,
      ),
      child: HistoryWidth(
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _key,
          child: NamedField(
            name: widget.hint,
            controller: widget.controller,
            child: TextField(
              autocorrect: false,
              controller: widget.controller,
              focusNode: _focus,
              textInputAction: TextInputAction.search,
              onChanged: _changed,
              onSubmitted: _now,
              decoration: searchDecoration(
                hintText: widget.hint,
                prefixIcon: Icon(Icons.search, color: KColors.textSecondary),
                suffixIcon: ListenableBuilder(
                  listenable: widget.controller,
                  builder: (context, _) => widget.controller.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          key: const ValueKey('twitch-history-search-clear'),
                          tooltip: l.commonClear,
                          onPressed: _clear,
                          icon: const Icon(Icons.close),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Loading, or an error with «Try again».
class HistoryWait extends StatelessWidget {
  const HistoryWait({super.key, required this.failed, required this.onRetry});

  final bool failed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (!failed) {
      return Semantics(
        key: const ValueKey('twitch-history-loading'),
        label: l.twitchHistoryLoading,
        // Never a scroll of its own: what does not fit is not drawn.
        child: const ExcludeSemantics(
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              maxHeight: double.infinity,
              child: RowShapes(),
            ),
          ),
        ),
      );
    }
    return EmptyState(
      key: const ValueKey('twitch-history-error'),
      icon: Icons.error_outline_rounded,
      title: l.twitchHistoryError,
      message: l.twitchHistoryErrorHint,
      action: KButton(
        key: const ValueKey('twitch-history-retry'),
        label: l.errorFixRetry,
        icon: Icons.refresh_rounded,
        primary: true,
        lens: true,
        autofocus: true,
        onPressed: onRetry,
      ),
    );
  }
}

/// The end of a list whose next page could not be read, or is asked for by
/// hand.
class HistoryMore extends StatelessWidget {
  const HistoryMore({
    super.key,
    required this.buttonKey,
    required this.label,
    required this.onPressed,
  });

  final Key buttonKey;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: KButton(key: buttonKey, label: label, onPressed: onPressed),
    ),
  );
}

/// A search without results.
class HistoryNothing extends StatelessWidget {
  const HistoryNothing({super.key});

  @override
  Widget build(BuildContext context) => EmptyState(
    key: const ValueKey('twitch-history-nothing'),
    icon: Icons.search_off_rounded,
    art: EmptyArt.search,
    title: context.l10n.twitchHistoryNothing,
    message: context.l10n.twitchHistoryNothingHint,
  );
}
