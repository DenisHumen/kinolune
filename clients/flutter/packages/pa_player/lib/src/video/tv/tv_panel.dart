// SPDX-License-Identifier: MPL-2.0
//
// The controls of the player of a TV (DSN-082): the drops of glass of the
// computer's player over the picture, the transport in the middle, what to
// choose on the right, and under them the line of time. Left and right on the
// line seek; «Up» goes to the buttons, «Down» comes back. The button in focus
// says its word: one at a time, or they cover the picture.
//
// It takes everything from outside and knows nothing of the app.

import 'package:flutter/material.dart';

import '../../ui/tokens.dart';
import '../player_bar.dart' show PlayerBarLayout, PlayerBarRow;

double _px(double pixels) => pixels / 2;

/// Makes one of the choices of the panel; [badge] lies over its button.
typedef TvChoose = Widget Function(
  Key key,
  IconData icon,
  String word,
  VoidCallback onPressed, {
  bool active,
  Widget? badge,
});

/// One of the things to choose: a round button, and its word over it while the
/// remote stands on it.
class TvPanelAction extends StatefulWidget {
  const TvPanelAction({super.key, required this.button, required this.word});

  final Widget button;
  final String word;

  @override
  State<TvPanelAction> createState() => _TvPanelActionState();
}

class _TvPanelActionState extends State<TvPanelAction> {
  bool _on = false;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    alignment: Alignment.topCenter,
    children: [
      Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (on) => setState(() => _on = on),
        child: widget.button,
      ),
      if (_on)
        Positioned(
          top: -_px(18),
          // «Следующая серия» whole, in large letters too (BUG-813).
          child: FractionalTranslation(
            translation: const Offset(0, -1),
            child: SizedBox(
              width: 1,
              child: OverflowBox(
                fit: OverflowBoxFit.deferToChild,
                maxWidth: double.infinity,
                // The button says it to a screen reader.
                child: ExcludeSemantics(
                  child: Text(
                    widget.word,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: _px(25),
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                      color: PaTokens.text,
                      shadows: _overPicture,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

const _overPicture = [
  Shadow(color: Color(0xB3000000), blurRadius: 6), // color-ignore: shadow
];

class TvPlayerPanel extends StatelessWidget {
  const TvPlayerPanel({
    super.key,
    required this.visible,
    required this.transport,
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

  /// From the start, back, the ring, forward, next; the ring is in the middle.
  final List<Widget> transport;
  final String title;
  final String facts;

  /// [TvPanelAction]s; the app's own buttons after them.
  final List<Widget> actions;

  /// Room under [line], for what stands over the panel.
  static double get under => 0;

  /// The buttons of a TV against those of a computer.
  static const scale = .84;

  /// The line of time with its times.
  final Widget line;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _shown(
        context,
        Stack(
          alignment: AlignmentDirectional.bottomStart,
          children: [
            if (resting)
              Text(
                time,
                key: const ValueKey('tv-panel-time'),
                style: TextStyle(
                  fontSize: _px(44),
                  fontWeight: FontWeight.w700,
                  color: PaTokens.text,
                  shadows: _overPicture,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            _rest(
              context,
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      key: const ValueKey('osd-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: _px(44),
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.2,
                        color: PaTokens.text,
                        shadows: _overPicture,
                      ),
                    ),
                  ),
                  if (facts.isNotEmpty) ...[
                    SizedBox(width: _px(24)),
                    Text(
                      facts,
                      key: const ValueKey('osd-ends-at'),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: _px(27),
                        height: 1.35,
                        color: PaTokens.textSecondary,
                        shadows: _overPicture,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      // Room for the word of the button in focus.
      SizedBox(height: _px(44)),
      // Not inside the fade: glass in a fading layer has nothing to look
      // through (DSN-053).
      PlayerBarRow(
        layout: PlayerBarLayout.tv,
        visible: visible,
        bare: resting,
        transport: transport,
        trailing: actions,
      ),
      SizedBox(height: _px(20)),
      _shown(context, _rest(context, line)),
    ],
  );

  Widget _shown(BuildContext context, Widget child) => AnimatedOpacity(
    opacity: visible ? 1 : 0,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : PaTokens.osdFade,
    child: child,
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
