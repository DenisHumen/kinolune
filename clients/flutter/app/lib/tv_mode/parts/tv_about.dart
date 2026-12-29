// SPDX-License-Identifier: MPL-2.0
//
// The words on a card whose picture fills the screen already (DSN-065,
// docs/design/tv-mode.md 5.4): the wide card of Home, an episode.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import 'tv_parts.dart';

/// The beginning of the story on the lower part of the card, 1.2 s after the
/// focus came to stay. The top stays a picture; only the ground under the
/// letters gets dark. Not before the person has pressed anything: what they
/// see first is the picture.
class TvAbout extends StatefulWidget {
  const TvAbout({
    super.key,
    required this.words,
    required this.shown,
    this.ring = false,
    this.from = .35,
    this.to = .59,
    this.foot = 0,
    this.onUp,
  });

  /// Room under the words for what the picture has at its lower edge.
  final double foot;

  /// The words came up or went.
  final ValueChanged<bool>? onUp;

  /// Shares of the height the dark under the letters begins and is full at.
  final double from, to;

  final String words;
  final bool shown;

  /// The ring stands in the corner: the words go right of it.
  final bool ring;

  static const after = Duration(milliseconds: 1200);

  @override
  State<TvAbout> createState() => _TvAboutState();
}

class _TvAboutState extends State<TvAbout> {
  Timer? _dwell;
  bool _up = false;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(TvAbout old) {
    super.didUpdateWidget(old);
    if (old.shown != widget.shown) _follow();
  }

  void _follow() {
    _dwell?.cancel();
    if (!widget.shown) {
      if (_up) {
        _up = false;
        // Not in the middle of a build.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_up) widget.onUp?.call(false);
        });
      }
      return;
    }
    _dwell = Timer(TvAbout.after, () {
      if (!mounted) return;
      setState(() => _up = true);
      widget.onUp?.call(true);
    });
  }

  @override
  void dispose() {
    _dwell?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AnimatedOpacity(
      key: const ValueKey('tv-first-about'),
      opacity: _up ? 1 : 0,
      duration: PaMotion.of(context)
          .duration(Duration(milliseconds: _up ? 150 : 120)),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              TvColours.room.withValues(alpha: 0),
              TvColours.room.withValues(alpha: .78),
              TvColours.room.withValues(alpha: .78),
            ],
            stops: [widget.from, widget.to, 1],
          ),
        ),
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              tvPx(widget.ring ? 104 : 20),
              tvPx(20),
              tvPx(20),
              tvPx(20) + widget.foot,
            ),
            child: Text(
              widget.words,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: tvPx(25),
                height: 32 / 25,
                color: TvColours.text,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
