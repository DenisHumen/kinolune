// SPDX-License-Identifier: MPL-2.0
//
// Image providers for artwork (LIB-013). Remote posters, backdrops and
// stills go through the core's disk cache ([ArtworkCache]): the core
// downloads the provider size variant for the pixels on screen, and Flutter
// decodes the local file at display size on its image threads, not the UI
// thread ([ResizeImage]).

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, consolidateHttpClientResponseBytes;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlassSettings, PaPerformanceProfile;

import '../integration/library.dart' show ArtworkCache;
import '../theme/kinolune_theme.dart' show KDensity;
import '../twitch/twitch_models.dart' show isTwitchLivePreview;

/// Artwork cache of the running app; set in `main()`. `null` in the demo
/// mode and in widget tests: remote art then loads with [NetworkImage].
ArtworkCache? appArtworkCache;

/// Decoded widths are rounded up to this step, so slightly different
/// layouts share one decoded image in Flutter's memory cache.
const _widthStep = 64;

/// Physical width to decode an image at for [logicalWidth] on screen.
int? decodeWidth(BuildContext context, double logicalWidth) {
  if (!logicalWidth.isFinite || logicalWidth <= 0) return null;
  final px = (logicalWidth * MediaQuery.devicePixelRatioOf(context)).ceil();
  return ((px + _widthStep - 1) ~/ _widthStep) * _widthStep;
}

/// Provider for [url] (http(s), `file://` or a local path) decoded at
/// [width] physical pixels (`null`: full size).
ImageProvider artworkProvider(String url, {int? width, ArtworkCache? cache}) =>
    ResizeImage.resizeIfNeeded(
      width,
      null,
      artworkSource(url, width: width, cache: cache),
    );

/// The provider under [artworkProvider], not resized: the cached file of
/// the size variant for [width] (UI-037 decodes it small for a blurred
/// copy; [ResizeImage]s do not nest).
ImageProvider artworkSource(String url, {int? width, ArtworkCache? cache}) {
  final c = cache ?? appArtworkCache;
  final remote = url.startsWith('http://') || url.startsWith('https://');
  final ImageProvider base;
  if (isLoopbackUrl(url)) {
    // Local art of a network source through the core's stream proxy
    // (LIB-019): already on this device, and its URL carries a per-process
    // token, so the disk cache would only fill up with copies.
    base = LoopbackArtworkImage(url);
  } else if (remote && isTwitchLivePreview(url)) {
    // A live frame (TWI-043): the same URL shows a new picture every few
    // minutes, so it never goes to the disk cache; its URL carries the
    // fetch version for Flutter's memory cache.
    base = NetworkImage(url);
  } else if (remote && c != null) {
    base = CachedArtworkImage(c, url, width: width);
  } else if (remote) {
    base = NetworkImage(url);
  } else if (url.startsWith(kAssetArtScheme)) {
    base = AssetImage(url.substring(kAssetArtScheme.length));
  } else {
    final path = url.startsWith('file://') ? Uri.parse(url).toFilePath() : url;
    base = FileImage(File(path));
  }
  return base;
}

/// The backdrops whose full size the core can get (`pa-imagecache`,
/// `size::screen_size`).
final _fullSize = RegExp(r'^https://image\.tmdb\.org/t/p/(w1280|original)/');

/// The widest ready size of TMDB; above it there is only the original.
const _widestReady = 1280;

/// Whether an original may be downloaded now: not over mobile data. Set by
/// the app's services, which know the network.
bool Function() mayDownloadFullSize = () => true;

/// Physical width of the display [context] is on, 0 when the platform does
/// not tell.
double _displayWidth(BuildContext context) {
  final view = View.of(context);
  final displays = view.platformDispatcher.displays;
  if (displays.isEmpty) return 0;
  return (displays.length == 1 ? displays.first : view.display).size.width;
}

/// The picture at [url] over the whole width of the screen (BUG-260),
/// [width] physical pixels wide: `first` shows at once, `sharp` (when there
/// is more to get) replaces it once it is on disk ([SharpenedImage]).
///
/// Only a computer and a TV ask for the full size. A phone, a tablet and a
/// device with little memory keep the ready sizes, as every other picture of
/// the app does: `first` is then their [artworkSource].
({ImageProvider first, ImageProvider? sharp}) screenArtworkSource(
  BuildContext context,
  String url, {
  required int? width,
}) {
  final cache = appArtworkCache;
  final kept = _fullSize.firstMatch(url)?[1];
  if (cache == null ||
      width == null ||
      kept == null ||
      KDensity.of(context).isPhone ||
      PaGlassSettings.maybeOf(context)?.performance ==
          PaPerformanceProfile.reduced) {
    return (first: artworkSource(url, width: width), sharp: null);
  }
  // Made for the display, not for the window: resizing the window must not
  // download the same original again.
  final screen = width > _widestReady
      ? math.max(width, _displayWidth(context).ceil())
      : width;
  final sharp = CachedArtworkImage(cache, url, width: screen, screen: true);
  // On disk already, or nothing smaller to show meanwhile.
  if (cache.cachedScreen(url, width: screen) != null ||
      kept == 'original' && cache.cached(url, width: width) == null) {
    return (first: sharp, sharp: null);
  }
  return (
    first: artworkSource(url, width: width),
    sharp: mayDownloadFullSize() ? sharp : null,
  );
}

/// [screenArtworkSource] decoded at [width], as [artworkProvider] does.
({ImageProvider first, ImageProvider? sharp}) screenArtworkProvider(
  BuildContext context,
  String url, {
  required int? width,
}) {
  final (:first, :sharp) = screenArtworkSource(context, url, width: width);
  return (
    first: ResizeImage.resizeIfNeeded(width, null, first),
    sharp: sharp == null
        ? null
        : ResizeImage.resizeIfNeeded(width, null, sharp),
  );
}

/// How long a page stays before its full size is asked for: walking past
/// titles downloads no originals.
const kFullSizeDelay = Duration(milliseconds: 300);

/// Full sizes on their way, at most two at a time: each holds a worker of
/// the core's bridge for the whole download, and the other calls of the app
/// need the rest of them. The page opened last goes first; one that was left
/// before its turn is not asked for at all.
class _FullSizes {
  static const _atOnce = 2;
  var _running = 0;
  final _waiting = <VoidCallback>[];

  /// Calls [start] when there is room; it must end with [done].
  void add(VoidCallback start) {
    _waiting.add(start);
    _next();
  }

  void remove(VoidCallback start) => _waiting.remove(start);

  void done() {
    _running--;
    _next();
  }

  void _next() {
    while (_running < _atOnce && _waiting.isNotEmpty) {
      _running++;
      _waiting.removeLast()();
    }
  }
}

final _fullSizes = _FullSizes();

/// Whole-screen pictures kept decoded in Flutter's memory cache, the latest
/// last. One on a 4K screen is 33 MB of the cache's 100: without a limit
/// three pages would push out every poster.
final _decoded = <Object>[];
const _decodedKept = 2;

/// Room for [_decodedKept] such pictures on top of Flutter's default, so
/// the posters keep theirs.
const _memoryWithScreens = (100 + 66) << 20;

void _keepDecoded(ImageProvider image, ImageConfiguration configuration) {
  final source = image is ResizeImage ? image.imageProvider : image;
  if (source is! CachedArtworkImage || !source.screen) return;
  image.obtainKey(configuration).then((key) {
    final memory = PaintingBinding.instance.imageCache;
    if (memory.maximumSizeBytes < _memoryWithScreens) {
      memory.maximumSizeBytes = _memoryWithScreens;
    }
    _decoded
      ..remove(key)
      ..add(key);
    while (_decoded.length > _decodedKept) {
      // One still on screen stays with its widget.
      memory.evict(_decoded.removeAt(0), includeLive: false);
    }
  });
}

/// [first] covering the box, replaced by [sharp] when that one is ready;
/// without it (offline, an error) [first] stays, and the next page showing
/// the picture tries again.
class SharpenedImage extends StatefulWidget {
  const SharpenedImage({
    super.key,
    required this.first,
    this.sharp,
    this.errorBuilder,
    this.frameBuilder,
  });

  final ImageProvider first;
  final ImageProvider? sharp;

  /// Shown when [first] cannot be had.
  final ImageErrorWidgetBuilder? errorBuilder;

  /// As [Image.frameBuilder].
  final ImageFrameBuilder? frameBuilder;

  @override
  State<SharpenedImage> createState() => _SharpenedImageState();
}

class _SharpenedImageState extends State<SharpenedImage> {
  late ImageConfiguration _configuration;
  Timer? _delay;
  VoidCallback? _start;
  bool _ready = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configuration = createLocalImageConfiguration(context);
    if (_start == null) _ask();
  }

  @override
  void didUpdateWidget(SharpenedImage old) {
    super.didUpdateWidget(old);
    if (old.first == widget.first && old.sharp == widget.sharp) return;
    if (old.sharp == widget.sharp) {
      _keepDecoded(widget.first, _configuration);
      return;
    }
    _ready = false;
    _forget();
    _ask();
  }

  void _ask() {
    _keepDecoded(widget.first, _configuration);
    final sharp = widget.sharp;
    if (sharp == null) return;
    final start = _start = () => _load(sharp);
    _delay = Timer(kFullSizeDelay, () => _fullSizes.add(start));
  }

  /// Runs to its end even when the page is left: the picture is then on disk
  /// for the next time.
  void _load(ImageProvider sharp) {
    final stream = sharp.resolve(_configuration);
    late final ImageStreamListener listener;
    void end({required bool ready}) {
      stream.removeListener(listener);
      _fullSizes.done();
      if (!ready) return;
      _keepDecoded(sharp, _configuration);
      if (mounted && widget.sharp == sharp) setState(() => _ready = true);
    }

    listener = ImageStreamListener((info, _) {
      info.dispose();
      end(ready: true);
    }, onError: (_, _) => end(ready: false));
    stream.addListener(listener);
  }

  void _forget() {
    _delay?.cancel();
    if (_start case final start?) _fullSizes.remove(start);
    _start = null;
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
    // Ready means decoded: the swap has no empty frame.
    image: _ready ? widget.sharp! : widget.first,
    fit: BoxFit.cover,
    excludeFromSemantics: true,
    gaplessPlayback: true,
    errorBuilder: widget.errorBuilder,
    frameBuilder: widget.frameBuilder,
  );
}

/// Prefix of art bundled with the app: `asset:<asset path>` (DOC-015, the
/// open films of the demo library).
const kAssetArtScheme = 'asset:';

/// `true` for an `http://` URL on this device (the core's stream proxy).
bool isLoopbackUrl(String url) {
  if (!url.startsWith('http://')) return false;
  final host = Uri.tryParse(url)?.host;
  return host == '127.0.0.1' || host == 'localhost' || host == '::1';
}

/// UI-076: done when the library's network sources are connected (or could
/// not be). Home is drawn before that; its pictures from those sources wait
/// here, not in the core's proxy, which serves 16 connections and turns the
/// next one away. Null: nothing to wait for.
Future<void>? loopbackArtReady;

/// A picture next to a film of a network source, through the core's stream
/// proxy. A few at a time: the player needs connections too.
@immutable
class LoopbackArtworkImage extends ImageProvider<LoopbackArtworkImage> {
  const LoopbackArtworkImage(this.url);

  final String url;

  static const connections = 8;

  // A connection nobody uses goes back to the proxy soon.
  static final _client = HttpClient()
    ..maxConnectionsPerHost = connections
    ..idleTimeout = const Duration(seconds: 3);

  @override
  Future<LoopbackArtworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<LoopbackArtworkImage>(this);

  @override
  ImageStreamCompleter loadImage(
    LoopbackArtworkImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(key, decode),
    scale: 1,
    debugLabel: key.url,
  );

  static Future<ui.Codec> _load(
    LoopbackArtworkImage key,
    ImageDecoderCallback decode,
  ) async {
    try {
      if (loopbackArtReady case final ready?) await ready;
      final request = await _client.getUrl(Uri.parse(key.url));
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        // Not the URL: it has the token of the proxy.
        throw HttpException('local art: ${response.statusCode}');
      }
      final bytes = await consolidateHttpClientResponseBytes(response);
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      // Asked for again the next time it is shown.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is LoopbackArtworkImage && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => 'LoopbackArtworkImage';
}

/// An artwork image from the core's disk cache: a cached file shows at
/// once, otherwise the core downloads it (off the UI thread) first.
@immutable
class CachedArtworkImage extends ImageProvider<CachedArtworkImage> {
  const CachedArtworkImage(
    this.cache,
    this.url, {
    this.width,
    this.screen = false,
  }) : assert(!screen || width != null);

  final ArtworkCache cache;
  final String url;

  /// Physical pixels on screen; picks the provider size variant.
  final int? width;

  /// Over the whole width of the screen: the only one that takes the full
  /// size from the provider ([ArtworkCache.resolveScreen]).
  final bool screen;

  @override
  Future<CachedArtworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<CachedArtworkImage>(this);

  @override
  ImageStreamCompleter loadImage(
    CachedArtworkImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(key, decode),
    scale: 1,
    debugLabel: key.url,
  );

  static Future<ui.Codec> _load(
    CachedArtworkImage key,
    ImageDecoderCallback decode,
  ) async {
    final path = key.screen
        ? key.cache.cachedScreen(key.url, width: key.width!) ??
              await key.cache.resolveScreen(key.url, width: key.width!)
        : key.cache.cached(key.url, width: key.width) ??
              await key.cache.resolve(key.url, width: key.width);
    if (path == null) {
      throw StateError('artwork not available offline: ${key.url}');
    }
    return decode(await ui.ImmutableBuffer.fromFilePath(path));
  }

  @override
  bool operator ==(Object other) =>
      other is CachedArtworkImage &&
      identical(other.cache, cache) &&
      other.url == url &&
      other.width == width &&
      other.screen == screen;

  @override
  int get hashCode => Object.hash(identityHashCode(cache), url, width, screen);

  @override
  String toString() =>
      'CachedArtworkImage("$url", width: $width, screen: $screen)';
}
