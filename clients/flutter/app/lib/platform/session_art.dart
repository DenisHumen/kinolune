// SPDX-License-Identifier: MPL-2.0
//
// The picture of what plays as a file of this computer, for MPRIS (DSN-078).
// The panel and the media widget of a Linux desktop draw it, and they should
// not fetch it: an address on the internet tells the site what is watched,
// and the address of the core's stream proxy has its token in it. A picture
// from the internet is in the artwork cache anyway; one from a source on the
// network is drawn small into a file of its own, one at a time.

import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../integration/library.dart' show ArtworkCache;
import '../integration/player.dart' show SystemMediaSession;
import '../twitch/twitch_models.dart' show isTwitchLivePreview;
import '../widgets/artwork.dart' show kDemoArtScheme;
import '../widgets/artwork_image.dart';
import 'continue_widget.dart' show ContinueWidget;

/// Gives the system's media session pictures it can open.
class SessionArt {
  SessionArt({
    SystemMediaSession? session,
    bool? supported,
    Future<Directory> Function()? cacheFolder,
    ArtworkCache? Function()? cache,
    Future<Uint8List?> Function(String uri)? render,
  }) : _session = session ?? SystemMediaSession.instance,
       supported =
           supported ??
           (!kIsWeb &&
               Platform.isLinux &&
               !Platform.environment.containsKey('FLUTTER_TEST')),
       _cacheFolder = cacheFolder ?? getApplicationCacheDirectory,
       _cache = cache ?? (() => appArtworkCache),
       _render = render ?? _draw;

  /// Physical width: 368 of the popup of the panel, at 200 %.
  static const width = 736;

  final SystemMediaSession _session;
  final bool supported;
  final Future<Directory> Function() _cacheFolder;
  final ArtworkCache? Function() _cache;
  final Future<Uint8List?> Function(String uri) _render;

  void start() {
    if (supported) _session.artworkFile = _file;
  }

  void dispose() {
    // Tear-offs of one method are equal: only its own is taken back.
    if (_session.artworkFile == _file) _session.artworkFile = null;
  }

  Future<String?> _file(String uri) async {
    final cache = _cache();
    final remote = uri.startsWith('http://') || uri.startsWith('https://');
    if (cache != null &&
        remote &&
        !isLoopbackUrl(uri) &&
        !isTwitchLivePreview(uri)) {
      return cache.cached(uri, width: width) ??
          await cache.resolve(uri, width: width);
    }
    final png = await _render(uri);
    if (png == null) return null;
    final folder = Directory('${(await _cacheFolder()).path}/now-playing');
    // Another name for every picture: desktops keep them by their address.
    // The name says nothing of the source, and never repeats.
    if (folder.existsSync()) await folder.delete(recursive: true);
    await folder.create(recursive: true);
    final file = File(
      '${folder.path}/${DateTime.now().microsecondsSinceEpoch}.png',
    );
    await file.writeAsBytes(png);
    return file.path;
  }

  static Future<Uint8List?> _draw(String uri) async {
    // The demo draws its pictures itself.
    if (uri.startsWith(kDemoArtScheme)) return null;
    final info = await ContinueWidget.loadArt(uri, width);
    if (info == null) return null;
    try {
      final data = await info.image.toByteData(format: ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      info.dispose();
    }
  }
}
