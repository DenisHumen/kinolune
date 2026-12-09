// SPDX-License-Identifier: MPL-2.0
//
// Stills in a card's glass preview (DSN-037, owner note 7 of 2026-12-09):
// a strip of up to six pictures of the title, three in view, that moves on
// by one every 2 s in a loop, stops while the pointer is over it and stands
// still under Reduce Motion. The pictures come from what the device
// already has: the backdrop and the episode stills of the metadata (TMDB),
// topped up for a film or an episode with frames of the seek previews
// (PLAY-009, a BIF or Jellyfin folder next to the file or previews made
// earlier; none are made for a glance), spread over the runtime without
// its first and last 10 % (logos, credits). Fewer than two — no strip. On
// mobile data only art already in the disk cache is shown and the file is
// not opened.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../integration/library.dart';
import '../offline/offline_downloads.dart' show OfflineNetwork;
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import 'artwork.dart';
import 'artwork_image.dart';

/// Most stills in a preview.
const previewStillsMax = 6;

/// Stills in view at once.
const previewStillsVisible = 3;

/// Time each position of the strip stays.
const previewStillsInterval = Duration(seconds: 2);

/// One picture of the strip.
sealed class PreviewStill {
  const PreviewStill();
}

/// A backdrop or an episode still (a provider URL, a local file, the demo
/// art); [seed] draws the demo art.
final class PreviewArt extends PreviewStill {
  const PreviewArt(this.url, this.seed);

  final String url;
  final String seed;
}

/// A frame of the seek previews.
final class PreviewFrame extends PreviewStill {
  const PreviewFrame(this.frame);

  final TrickplayPreview frame;
}

/// [count] positions spread over [durationMs] without its first and last
/// 10 %.
List<int> previewFramePositions(int durationMs, int count) => [
  for (var i = 0; i < count; i++)
    (durationMs * (.1 + .8 * (i + .5) / count)).round(),
];

/// Up to [max] of [list], evenly spread over it.
List<T> spreadOver<T>(List<T> list, int max) {
  if (list.length <= max) return list;
  return [for (var i = 0; i < max; i++) list[(i * list.length) ~/ max]];
}

/// The stills of [item] from [library] (without its own backdrop unless
/// [withBackdrop]: the TV plaque shows it above). On a [metered] network remote art
/// counts only if [cache] has it for [width] pixels, and no file is
/// opened for frames.
Future<List<PreviewStill>> loadPreviewStills(
  Library library,
  LibraryItem item, {
  bool withBackdrop = true,
  bool metered = false,
  ArtworkCache? cache,
  int? width,
}) async {
  final art = <PreviewArt>[];
  final seen = <String>{};
  void add(String? url, String seed) {
    if (url == null || url.isEmpty) return;
    final demo = url.startsWith(kDemoArtScheme);
    if (metered && !demo && !_onDevice(url, cache, width)) return;
    if (!seen.add(demo ? '$url#$seed' : url)) return;
    art.add(PreviewArt(url, seed));
  }

  if (withBackdrop) {
    add(item.backdropUrl, item.id);
  } else if (item.backdropUrl case final b?) {
    seen.add(b.startsWith(kDemoArtScheme) ? '$b#${item.id}' : b);
  }
  if (item.kind == ItemKind.show) {
    try {
      final episodes = await library
          .episodes(item.id)
          .first
          .timeout(const Duration(seconds: 2));
      final stills = [
        for (final e in episodes)
          if (e.backdropUrl != null) e,
      ];
      for (final e in spreadOver(stills, previewStillsMax)) {
        add(e.backdropUrl, e.id);
      }
    } catch (_) {
      // The show's own backdrop alone.
    }
  }
  final List<PreviewStill> out = [...art.take(previewStillsMax)];
  final duration = item.durationMs ?? 0;
  final want = previewStillsMax - out.length;
  if (!metered &&
      want > 0 &&
      duration > 0 &&
      (item.kind == ItemKind.movie || item.kind == ItemKind.episode) &&
      library is LibraryPreviewFrames) {
    try {
      final frames = await (library as LibraryPreviewFrames).previewFrames(
        item,
        previewFramePositions(duration, want),
      );
      out.addAll(frames.take(want).map(PreviewFrame.new));
    } catch (e) {
      debugPrint('Preview stills: no frames: $e');
    }
  }
  return out;
}

bool _onDevice(String url, ArtworkCache? cache, int? width) {
  final remote = url.startsWith('http://') || url.startsWith('https://');
  if (!remote || isLoopbackUrl(url)) return true;
  return cache?.cached(url, width: width) != null;
}

/// The strip of stills of [item] in its glass preview; nothing until they
/// are loaded, and nothing if there are fewer than two.
class PreviewStillsStrip extends StatefulWidget {
  const PreviewStillsStrip({
    super.key,
    required this.item,
    this.withBackdrop = true,
    this.loader,
  });

  final LibraryItem item;

  /// Whether the item's own backdrop is one of the stills (not where the
  /// page shows it already).
  final bool withBackdrop;

  /// Loads the stills (tests); by default [loadPreviewStills] over the
  /// app's library.
  final Future<List<PreviewStill>> Function(LibraryItem item)? loader;

  /// Stills of the last titles previewed.
  static final _cache = <String, List<PreviewStill>>{};

  /// Forgets the stills loaded so far (tests).
  @visibleForTesting
  static void clearCache() => _cache.clear();

  @override
  State<PreviewStillsStrip> createState() => _PreviewStillsStripState();
}

class _PreviewStillsStripState extends State<PreviewStillsStrip>
    with SingleTickerProviderStateMixin {
  List<PreviewStill>? _stills;
  late final AnimationController _slide = AnimationController(vsync: this)
    ..addStatusListener(_slid);
  Timer? _timer;
  int _start = 0;
  bool _hover = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _stills = PreviewStillsStrip._cache[_key];
  }

  String get _key => '${widget.item.id}#${widget.withBackdrop}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stills == null && !_loading) {
      _loading = true;
      unawaited(_load());
    }
    _schedule();
  }

  Future<void> _load() async {
    final id = _key;
    List<PreviewStill> stills = const [];
    try {
      if (widget.loader case final load?) {
        stills = await load(widget.item);
      } else {
        final services = context.getInheritedWidgetOfExactType<Services>();
        final app = services?.notifier;
        if (app != null) {
          final width = (240 * MediaQuery.devicePixelRatioOf(context)).ceil();
          stills = await loadPreviewStills(
            app.library,
            widget.item,
            withBackdrop: widget.withBackdrop,
            metered: app.offline?.network == OfflineNetwork.metered,
            cache: appArtworkCache,
            width: ((width + 63) ~/ 64) * 64,
          );
        }
      }
    } catch (e) {
      debugPrint('Preview stills unavailable: $e');
    }
    final cache = PreviewStillsStrip._cache;
    if (cache.length >= 32) cache.remove(cache.keys.first);
    cache[id] = stills;
    if (!mounted) return;
    setState(() => _stills = stills);
    _schedule();
  }

  /// Moves on every [previewStillsInterval] while more stills wait than
  /// are in view, the pointer is not over the strip and motion is on.
  void _schedule() {
    final n = _stills?.length ?? 0;
    final motion = PaMotion.of(context);
    final run = n > previewStillsVisible && !_hover && !motion.reduceMotion;
    if (!run) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _slide.duration = motion.slow;
    _timer ??= Timer.periodic(previewStillsInterval, (_) {
      if (mounted && !_slide.isAnimating) _slide.forward(from: 0);
    });
  }

  void _slid(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final n = _stills?.length ?? 0;
    if (n == 0) return;
    setState(() => _start = (_start + 1) % n);
    _slide.value = 0;
  }

  void _setHover(bool hover) {
    if (_hover == hover) return;
    _hover = hover;
    _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stills = _stills;
    final motion = PaMotion.of(context);
    final show = stills != null && stills.length >= 2;
    final Widget child = !show
        ? const SizedBox(width: double.infinity)
        : Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: MouseRegion(
              onEnter: (_) => _setHover(true),
              onExit: (_) => _setHover(false),
              // The pictures are decoration: the preview names the title.
              child: ExcludeSemantics(
                child: LayoutBuilder(
                  builder: (context, c) => _strip(stills, c.maxWidth),
                ),
              ),
            ),
          );
    // Under Reduce Motion the strip appears at once (and a zero-length
    // AnimatedSize re-lays itself out during layout).
    if (motion.reduceMotion) return child;
    return AnimatedSize(
      duration: motion.normal,
      curve: motion.standard,
      alignment: Alignment.topCenter,
      child: child,
    );
  }

  Widget _strip(List<PreviewStill> stills, double width) {
    const gap = 6.0;
    final visible = stills.length < previewStillsVisible
        ? stills.length
        : previewStillsVisible;
    final tile =
        (width - gap * (previewStillsVisible - 1)) / previewStillsVisible;
    final height = tile * 9 / 16;
    final loops = stills.length > previewStillsVisible;
    final count = loops ? visible + 1 : visible;
    return SizedBox(
      key: const ValueKey('card-preview-stills'),
      width: width,
      height: height,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _slide,
          builder: (context, _) {
            final shift = _slide.drive(CurveTween(curve: Curves.easeInOut));
            final dx = -shift.value * (tile + gap);
            return Stack(
              children: [
                for (var i = 0; i < count; i++)
                  Positioned(
                    left: i * (tile + gap) + dx,
                    top: 0,
                    width: tile,
                    height: height,
                    child: _StillTile(
                      still: stills[(_start + i) % stills.length],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StillTile extends StatelessWidget {
  const _StillTile({required this.still});

  final PreviewStill still;

  @override
  Widget build(BuildContext context) {
    final picture = switch (still) {
      PreviewArt(:final url, :final seed) => Artwork(
        url: url,
        seed: seed,
        style: ArtStyle.backdrop,
      ),
      PreviewFrame(:final frame) => _FrameImage(frame: frame),
    };
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: KColors.overlay(.12), width: .5),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ColoredBox(color: KColors.overlay(.06), child: picture),
      ),
    );
  }
}

/// A seek preview: the whole JPEG, or its tile of a sheet.
class _FrameImage extends StatelessWidget {
  const _FrameImage({required this.frame});

  final TrickplayPreview frame;

  @override
  Widget build(BuildContext context) {
    final image = Image.memory(
      frame.jpeg,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
    );
    if (!frame.isTile) return SizedBox.expand(child: image);
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: frame.cropWidth.toDouble(),
        height: frame.cropHeight.toDouble(),
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: 0,
            minHeight: 0,
            maxWidth: double.infinity,
            maxHeight: double.infinity,
            child: Transform.translate(
              offset: Offset(-frame.cropX.toDouble(), -frame.cropY.toDouble()),
              child: Image.memory(
                frame.jpeg,
                gaplessPlayback: true,
                excludeFromSemantics: true,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
