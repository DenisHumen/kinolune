// SPDX-License-Identifier: MPL-2.0
//
// Image providers for artwork (LIB-013). Remote posters, backdrops and
// stills go through the core's disk cache ([ArtworkCache]): the core
// downloads the provider size variant for the pixels on screen, and Flutter
// decodes the local file at display size on its image threads, not the UI
// thread ([ResizeImage]).

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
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
    base = NetworkImage(url);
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

/// The picture at [url] over the whole width of the screen (BUG-260),
/// [width] physical pixels wide: `first` shows at once, `sharp` (when there
/// is more to get) replaces it once it is on disk ([SharpenedImage]).
///
/// A phone and a device with little memory keep the ready sizes, as every
/// other picture of the app does: `first` is then their [artworkSource].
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
      KDensity.of(context).isCompact(context) ||
      PaGlassSettings.maybeOf(context)?.performance ==
          PaPerformanceProfile.reduced) {
    return (first: artworkSource(url, width: width), sharp: null);
  }
  final sharp = CachedArtworkImage(cache, url, width: width, screen: true);
  // On disk already, or nothing smaller to show meanwhile.
  if (kept == 'original' || cache.cachedScreen(url, width: width) != null) {
    return (first: sharp, sharp: null);
  }
  return (first: artworkSource(url, width: width), sharp: sharp);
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

/// [first] covering the box, replaced by [sharp] when that one is ready;
/// without it (offline, an error) [first] stays.
class SharpenedImage extends StatefulWidget {
  const SharpenedImage({
    super.key,
    required this.first,
    this.sharp,
    this.errorBuilder,
  });

  final ImageProvider first;
  final ImageProvider? sharp;

  /// Shown when [first] cannot be had.
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  State<SharpenedImage> createState() => _SharpenedImageState();
}

class _SharpenedImageState extends State<SharpenedImage> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener((info, _) {
    info.dispose();
    if (mounted && !_ready) setState(() => _ready = true);
  }, onError: (_, _) {});
  bool _ready = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _listen();
  }

  @override
  void didUpdateWidget(SharpenedImage old) {
    super.didUpdateWidget(old);
    if (old.sharp == widget.sharp) return;
    _ready = false;
    _listen();
  }

  void _listen() {
    final stream = widget.sharp?.resolve(
      createLocalImageConfiguration(context),
    );
    if (stream != null && stream.key == _stream?.key) return;
    // The new one first: a picture both share is not dropped in between.
    stream?.addListener(_listener);
    _stream?.removeListener(_listener);
    _stream = stream;
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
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
