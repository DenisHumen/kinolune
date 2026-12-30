// SPDX-License-Identifier: MPL-2.0
//
// The music or the book that plays, in the top bar of a TV (DSN-064,
// docs/design/tv-mode.md 9, 10.7): its cover with a thread of light for how
// far it is. «OK» opens «Now Playing». Nothing lies over the page any more;
// the pause is in the quick menu.

import 'package:flutter/widgets.dart';
import 'package:pa_player/pa_player.dart' show Artwork;

import '../../screens/audiobooks/book_player_screen.dart'
    show PlayingBookArt, openBookPlayer;
import '../../screens/playback.dart' show openNowPlaying;
import '../../services/app_services.dart';
import '../../widgets/focusable.dart';
import '../parts/tv_parts.dart';

class TvNowPlaying extends StatelessWidget {
  const TvNowPlaying({super.key});

  static final _size = tvPx(60);

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final music = services.music;
    final books = services.audiobooks;
    return ListenableBuilder(
      listenable: Listenable.merge([music, books, books.player]),
      builder: (context, _) {
        final track = music.current;
        final book = books.player.book;
        // The same choice as the mini player of the other shells.
        final reads = book != null && (track == null || books.bookIsLatest);
        if (track == null && !reads) return const SizedBox.shrink();
        final (at, whole) = reads
            ? (books.player.position, books.player.duration)
            : (music.position, music.duration);
        final share = whole <= Duration.zero
            ? 0.0
            : (at.inMilliseconds / whole.inMilliseconds).clamp(0.0, 1.0);
        return Padding(
          padding: EdgeInsets.only(right: tvPx(6)),
          child: KFocusable(
            key: const ValueKey('nav-tv-playing'),
            onActivate: () =>
                reads ? openBookPlayer(context) : openNowPlaying(context),
            radius: _size / 2,
            focusScale: 1,
            light: false,
            shadow: false,
            frame: false,
            // The rim is outside of the picture.
            clip: false,
            semanticLabel: reads ? book.title : track!.title,
            builder: (context, focused) => TvRim(
              focused: focused,
              radius: _size / 2,
              child: SizedBox.square(
                dimension: _size,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(_size / 2),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (reads)
                        PlayingBookArt(service: books)
                      else
                        Artwork(request: track, radius: 0),
                      CustomPaint(painter: TvThread(share)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// How much of it has played: light along the lower edge of the cover, from
/// left to right.
class TvThread extends CustomPainter {
  const TvThread(this.share);

  final double share;

  @override
  void paint(Canvas canvas, Size size) {
    final width = tvPx(6);
    final box = (Offset.zero & size).deflate(width / 2);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width;
    // The lower half of the circle, minus a little at both ends.
    const from = 2.88, sweep = -2.62;
    canvas
      ..drawArc(
        box,
        from,
        sweep,
        false,
        pen..color = TvColours.room.withValues(alpha: .55),
      )
      ..drawArc(box, from, sweep * share, false, pen..color = TvColours.text);
  }

  @override
  bool shouldRepaint(TvThread old) => old.share != share;
}
