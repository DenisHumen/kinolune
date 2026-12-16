// SPDX-License-Identifier: MPL-2.0
//
// UI-074: which internet trailer a title has is found ahead of time, so the
// frame of the trailer stands on the page when it opens. Works in small
// batches while the library is quiet: some time after the start and after a
// scan. Asks TMDB for the list of videos only; YouTube and Vimeo are not
// touched before a page is opened. Off with «Трейлеры из интернета».

import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';

import '../integration/library.dart' show LibraryTrailers;
import '../services/app_services.dart';
import 'trailer_platform.dart';
import 'trailer_settings.dart';

class TrailerPreparer {
  TrailerPreparer(
    this.services, {
    TrailerPlatform? platform,
    this.quiet = const Duration(seconds: 15),
    this.between = const Duration(seconds: 2),
    this.batch = 40,
  }) : _platform = platform ?? TrailerPlatform.instance;

  final AppServices services;
  final TrailerPlatform _platform;

  /// No scan for this long before the work starts.
  final Duration quiet;

  /// A breath between two batches.
  final Duration between;
  final int batch;

  Timer? _timer;
  bool _scanned = true;
  bool _running = false;
  bool _stopped = false;

  void start() {
    services.addListener(_onServices);
    _onServices();
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    services.removeListener(_onServices);
  }

  void _onServices() {
    if (services.scanning) {
      _scanned = true;
      _timer?.cancel();
      _timer = null;
    } else if (_scanned && services.loaded && _timer == null && !_running) {
      _timer = Timer(quiet, () {
        _timer = null;
        unawaited(run());
      });
    }
  }

  /// One pass over the titles that have no trailer picked yet.
  @visibleForTesting
  Future<void> run() async {
    final library = services.library;
    if (_running || library is! LibraryTrailers) return;
    _running = true;
    _scanned = false;
    try {
      final settings = await TrailerSettings.read(services.preferences);
      if (!settings.internet || await _platform.metered()) return;
      final language =
          (services.locale.value ?? PlatformDispatcher.instance.locale)
              .toLanguageTag();
      while (!_stopped && !services.scanning) {
        final done = await (library as LibraryTrailers).prepareTrailers(
          uiLanguage: language,
          limit: batch,
        );
        if (done == 0) break;
        await Future<void>.delayed(between);
      }
    } catch (e) {
      debugPrint('Trailers not prepared: $e');
    } finally {
      _running = false;
    }
  }
}
