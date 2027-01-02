// SPDX-License-Identifier: MPL-2.0
//
// The panel of the player of a TV (DSN-068, docs/design/tv-mode.md 10.5): one
// low piece of glass, a fifth of the screen, so that faces stay in sight. The
// ring is the pause and the watched part, beside it what plays and when it
// ends, on the right what to choose, each with its word, below the line of
// time. What a remote has other keys for (ten seconds, back, full screen) is
// not here.
//
// It takes everything from outside and knows nothing of the app.

import 'package:flutter/material.dart';

import '../../ui/tokens.dart';
import '../player_bar.dart' show PlayerBarSurface;

double _px(double pixels) => pixels / 2;

/// Makes one of the choices of the panel; [badge] lies over its button.
typedef TvChoose =
    Widget Function(
      Key key,
      IconData icon,
      String word,
      VoidCallback onPressed, {
      bool active,
      Widget? badge,
    });

/// One of the things to choose: a round button and its word.
class TvPanelAction extends StatelessWidget {
  const TvPanelAction({super.key, required this.button, required this.word});

  final Widget button;
  final String word;

  @override
  Widget build(BuildContext context) => Container(
    // «Следующая серия» whole, in large letters too (BUG-813).
    constraints: BoxConstraints(
      minWidth: _px(120),
      maxWidth: MediaQuery.textScalerOf(context).scale(_px(250)) + _px(24),
    ),
    padding: EdgeInsets.symmetric(horizontal: _px(12)),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        SizedBox(height: _px(4)),
        // The button says it to a screen reader.
        ExcludeSemantics(
          child: Text(
            word,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: _px(25),
              height: 1.2,
              color: PaTokens.textSecondary,
            ),
          ),
        ),
      ],
    ),
  );
}

class TvPlayerPanel extends StatelessWidget {
  const TvPlayerPanel({
    super.key,
    required this.visible,
    required this.ring,
    required this.title,
    required this.facts,
    required this.actions,
    required this.line,
    this.resting = false,
    this.time = '',
  });

  /// A long pause: the ring and [time] alone.
  final bool resting;
  final String time;

  final bool visible;
  final Widget ring;
  final String title;
  final String facts;

  /// [TvPanelAction]s; the app's own buttons after them.
  final List<Widget> actions;

  /// Room under [line], for what stands over the panel.
  static double get under => _px(20);

  /// The line of time with its times.
  final Widget line;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: visible ? 1 : 0,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : PaTokens.osdFade,
    child: Stack(
      key: const ValueKey('osd-bar'),
      children: [
        Positioned.fill(
          child: _rest(context, PlayerBarSurface(radius: _px(32))),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(_px(36), _px(24), _px(40), under),
          child: Row(
            children: [
              ring,
              SizedBox(width: _px(36)),
              Expanded(
                child: Stack(
                  alignment: AlignmentDirectional.centerStart,
                  children: [
                    if (resting)
                      Text(
                        time,
                        key: const ValueKey('tv-panel-time'),
                        style: TextStyle(
                          fontSize: _px(38),
                          fontWeight: FontWeight.w700,
                          color: PaTokens.text,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    _rest(
                      context,
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: EdgeInsets.only(top: _px(8)),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        title,
                                        key: const ValueKey('osd-title'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: _px(38),
                                          height: 1.2,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -.2,
                                          color: PaTokens.text,
                                        ),
                                      ),
                                      if (facts.isNotEmpty)
                                        Text(
                                          facts,
                                          key: const ValueKey('osd-ends-at'),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: _px(25),
                                            height: 1.35,
                                            color: PaTokens.textSecondary,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              SizedBox(width: _px(24)),
                              ...actions,
                            ],
                          ),
                          SizedBox(height: _px(4)),
                          line,
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  /// What a long pause does not need.
  Widget _rest(BuildContext context, Widget child) => AnimatedOpacity(
    opacity: resting ? 0 : 1,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 600),
    child: child,
  );
}
