// SPDX-License-Identifier: MPL-2.0
//
// Image providers for artwork (LIB-013). Remote posters, backdrops and
// stills go through the core's disk cache ([ArtworkCache]): the core
// downloads the provider size variant for the pixels on screen, and Flutter
// decodes the local file at display size on its image threads, not the UI
// thread ([ResizeImage]).

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, consolidateHttpClientResponseBytes;
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart' show ArtworkCache;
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
  const CachedArtworkImage(this.cache, this.url, {this.width});

  final ArtworkCache cache;
  final String url;

  /// Physical pixels on screen; picks the provider size variant.
  final int? width;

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
    final path =
        key.cache.cached(key.url, width: key.width) ??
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
      other.width == width;

  @override
  int get hashCode => Object.hash(identityHashCode(cache), url, width);

  @override
  String toString() => 'CachedArtworkImage("$url", width: $width)';
}
