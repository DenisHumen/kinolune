// SPDX-License-Identifier: MPL-2.0
//
// TWI-021: the information panel of the Twitch player on a TV, opened with
// «вниз» on the remote: what plays, the chapters by category, quality,
// latency, the chat, and the phone («Ответить с телефона», «Показать на
// телефоне» — cards of TWI-038). Back closes it.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../../l10n/l10n.dart';
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_models.dart';
import '../../widgets/focusable.dart';
import 'twitch_widgets.dart';

/// What the panel shows now; read again after every action.
class TwitchTvPanelModel {
  const TwitchTvPanelModel({
    required this.title,
    required this.quality,
    required this.onQuality,
    this.category,
    this.chapters = const [],
    this.position = Duration.zero,
    this.onChapter,
    this.latency,
    this.onLatency,
    this.chatOn,
    this.onChat,
    this.onReply,
    this.onPhone,
  });

  final String title;

  /// The category on air.
  final String? category;

  /// Chapters of a VOD; empty: no row.
  final List<TwitchChapter> chapters;
  final Duration position;
  final ValueChanged<Duration>? onChapter;

  final String quality;
  final Future<void> Function() onQuality;

  /// The latency mode; null: a VOD.
  final String? latency;
  final Future<void> Function()? onLatency;

  /// The chat is shown; null: there is none.
  final bool? chatOn;
  final VoidCallback? onChat;

  /// Sends the card to the phone; false: not sent. Null: not offered.
  final Future<bool> Function()? onReply;
  final Future<bool> Function()? onPhone;
}

Future<void> showTwitchTvPanel(
  BuildContext context, {
  required TwitchTvPanelModel Function() model,
}) {
  final reduce = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: reduce
        ? Duration.zero
        : const Duration(milliseconds: 220),
    pageBuilder: (context, _, _) => Align(
      alignment: Alignment.bottomCenter,
      child: TwitchTvPanel(model: model),
    ),
    transitionBuilder: (context, a, _, child) => SlideTransition(
      position: Tween(
        begin: const Offset(0, .25),
        end: Offset.zero,
      ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(a),
      child: FadeTransition(opacity: a, child: child),
    ),
  );
}

class TwitchTvPanel extends StatefulWidget {
  const TwitchTvPanel({super.key, required this.model});

  final TwitchTvPanelModel Function() model;

  @override
  State<TwitchTvPanel> createState() => _TwitchTvPanelState();
}

class _TwitchTvPanelState extends State<TwitchTvPanel> {
  /// The answer of the last card sent to the phone.
  bool? _sent;
  var _sending = false;

  Future<void> _run(FutureOr<void> Function()? action) async {
    final button = FocusManager.instance.primaryFocus;
    await action?.call();
    if (!mounted) return;
    setState(() {});
    // Another quality or latency is a new player under the panel, and a new
    // player takes the focus: the remote stays with the panel.
    for (var i = 0; i < 3; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
      if (button?.context?.mounted ?? false) button!.requestFocus();
      setState(() {});
    }
  }

  Future<void> _send(Future<bool> Function() send) async {
    if (_sending) return;
    _sending = true;
    var ok = false;
    try {
      ok = await send();
    } finally {
      _sending = false;
      if (mounted) setState(() => _sent = ok);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final m = widget.model();
    final sorted = [...m.chapters]..sort((a, b) => a.start.compareTo(b.start));
    var current = 0;
    for (final (i, c) in sorted.indexed) {
      if (c.start <= m.position) current = i;
    }
    final category = m.category;
    final chat = m.chatOn;
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 0, 48, 36),
      child: PaGlass(
        key: const ValueKey('twitch-tv-panel'),
        level: PaGlassLevel.thick,
        borderRadius: BorderRadius.circular(d.panelRadius),
        child: Material(
          type: MaterialType.transparency,
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: l.twitchTvPanelLabel,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    m.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                  if (category != null && category.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      category,
                      key: const ValueKey('twitch-tv-panel-category'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                  if (sorted.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      clipBehavior: Clip.none,
                      child: Row(
                        children: [
                          for (final (i, c) in sorted.indexed)
                            Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: KButton(
                                key: ValueKey('twitch-tv-panel-chapter-$i'),
                                label: l.twitchChapterAt(
                                  c.gameName ?? l.twitchPlayerVod,
                                  formatLength(c.start),
                                ),
                                primary: i == current,
                                autofocus: i == current,
                                onPressed: () {
                                  m.onChapter?.call(c.start);
                                  Navigator.of(context).pop();
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      KButton(
                        key: const ValueKey('twitch-tv-panel-quality'),
                        icon: Icons.high_quality_rounded,
                        label: '${l.twitchPlayerQuality}: ${m.quality}',
                        autofocus: sorted.isEmpty,
                        onPressed: () => unawaited(_run(m.onQuality)),
                      ),
                      if (m.latency case final latency?)
                        KButton(
                          key: const ValueKey('twitch-tv-panel-latency'),
                          icon: Icons.bolt_rounded,
                          label: '${l.twitchPlayerLatencyMode}: $latency',
                          onPressed: () => unawaited(_run(m.onLatency)),
                        ),
                      if (chat != null)
                        KButton(
                          key: const ValueKey('twitch-tv-panel-chat'),
                          icon: chat
                              ? Icons.speaker_notes_off_outlined
                              : Icons.chat_outlined,
                          label: chat
                              ? l.twitchPlayerHideChat
                              : l.twitchPlayerShowChat,
                          onPressed: () => unawaited(_run(m.onChat)),
                        ),
                      if (m.onReply case final reply?)
                        KButton(
                          key: const ValueKey('twitch-tv-panel-reply'),
                          icon: Icons.reply_rounded,
                          label: l.twitchTvPanelReply,
                          onPressed: () => unawaited(_send(reply)),
                        ),
                      if (m.onPhone case final phone?)
                        KButton(
                          key: const ValueKey('twitch-tv-panel-phone'),
                          icon: Icons.phone_iphone_rounded,
                          label: l.twitchTvPanelShowOnPhone,
                          onPressed: () => unawaited(_send(phone)),
                        ),
                    ],
                  ),
                  if (_sent case final sent?) ...[
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        sent ? l.twitchLinkSentToPhone : l.twitchLinkNotSent,
                        key: const ValueKey('twitch-tv-panel-sent'),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
