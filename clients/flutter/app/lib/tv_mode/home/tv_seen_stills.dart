// SPDX-License-Identifier: MPL-2.0
//
// A show without a trailer of its own comes alive too (DSN-065,
// docs/design/tv-mode.md 10.1): the stills of the episodes that were watched
// last, one after another over its large picture, once. Only of those that
// were watched to the end: one of a started episode may be from the part
// still to come. A film has no such pictures, the frames of its seek previews
// are far too small for a whole screen, and it keeps its picture.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlassSettings, PaPerformanceProfile;

import '../../integration/library.dart';
import '../../offline/offline_downloads.dart' show OfflineNetwork;
import '../../screens/season_art.dart' show ArtCrossFade, heroStillUrl;
import '../../services/app_services.dart';
import '../../widgets/artwork.dart' show kDemoArtScheme;
import '../../widgets/artwork_image.dart'
    show decodeWidth, screenArtworkProvider;
import '../../widgets/hero_art.dart';

/// Most stills of one show, and how long each stays.
const tvSeenStillsMax = 4;
const tvSeenStillStays = Duration(seconds: 4);

/// One still and the episode it is of.
typedef TvSeenStill = ({String id, String url});

/// The last watched episodes of [show] with a still of their own, in the
/// order they were told; empty with fewer than two.
List<TvSeenStill> tvSeenStillsOf(LibraryItem show, List<ShowEpisode> episodes) {
  final seen = <String>{?show.backdropUrl, ''};
  final stills = <TvSeenStill>[
    for (final e in episodes)
      if (e.watched && e.item.season != 0)
        if (e.item.backdropUrl case final url? when seen.add(url))
          (id: e.item.id, url: heroStillUrl(url)),
  ];
  return stills.length < 2
      ? const []
      : stills.sublist(
          stills.length > tvSeenStillsMax ? stills.length - tvSeenStillsMax : 0,
        );
}

/// Shows them over whatever is below; [onOver] when there is nothing more to
/// show, or was nothing at all.
class TvSeenStills extends StatefulWidget {
  const TvSeenStills({super.key, required this.show, required this.onOver});

  final LibraryItem show;
  final VoidCallback onOver;

  static const fade = Duration(milliseconds: 700);

  @override
  State<TvSeenStills> createState() => _TvSeenStillsState();
}

class _TvSeenStillsState extends State<TvSeenStills> {
  TvSeenStill? _still;
  bool _shown = false, _started = false;
  Completer<void>? _pause;
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_run());
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (!(_pause?.isCompleted ?? true)) _pause!.complete();
    super.dispose();
  }

  Future<void> _wait(Duration time) {
    final pause = _pause = Completer<void>();
    _timer = Timer(time, pause.complete);
    return pause.future;
  }

  Future<void> _run() async {
    for (final still in await _find()) {
      if (!mounted) return;
      // One that cannot be read is left out: nothing stands in for it.
      if (!await _load(still.url)) continue;
      if (!mounted) return;
      setState(() {
        _still = still;
        _shown = true;
      });
      await _wait(tvSeenStillStays);
    }
    if (!mounted) return;
    if (_shown) {
      setState(() => _shown = false);
      await _wait(TvSeenStills.fade);
    }
    if (mounted) widget.onOver();
  }

  Future<List<TvSeenStill>> _find() async {
    final services = Services.read(context);
    // Whole screens over mobile data, or on a device that saves its strength.
    if (services.offline?.network == OfflineNetwork.metered ||
        PaGlassSettings.maybeOf(context)?.performance ==
            PaPerformanceProfile.reduced) {
      return const [];
    }
    final library = services.library;
    if (library is! LibraryEpisodes) return const [];
    try {
      final episodes = await (library as LibraryEpisodes)
          .showEpisodes(widget.show.id)
          .first
          .timeout(const Duration(seconds: 2));
      return tvSeenStillsOf(widget.show, episodes.episodes);
    } catch (e) {
      debugPrint('Stills of ${widget.show.id} not read: $e');
      return const [];
    }
  }

  Future<bool> _load(String url) async {
    if (url.startsWith(kDemoArtScheme)) return true;
    var read = true;
    await precacheImage(
      screenArtworkProvider(
        context,
        url,
        width: decodeWidth(context, MediaQuery.sizeOf(context).width),
      ).first,
      context,
      onError: (_, _) => read = false,
    );
    return read;
  }

  @override
  Widget build(BuildContext context) {
    final still = _still;
    return AnimatedOpacity(
      key: const ValueKey('tv-first-stills'),
      opacity: _shown ? 1 : 0,
      duration: TvSeenStills.fade,
      child: still == null
          ? const SizedBox.expand()
          : ArtCrossFade(
              artKey: still.url,
              child: HeroArt(
                backdropUrl: still.url,
                posterUrl: null,
                seed: still.id,
              ),
            ),
    );
  }
}
