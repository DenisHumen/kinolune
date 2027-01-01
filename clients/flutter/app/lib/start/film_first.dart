// SPDX-License-Identifier: MPL-2.0
//
// BUG-750: the film comes first. On mobile data and outside the home a film
// shares one thin link with the analysis of the library, previews and
// downloads, and did not start. The core gives way by itself
// (`pa_sources::film_first`); the app tells it that a film is open and what
// network this is.

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart' show filmFirst;
import 'package:pa_player/pa_player.dart' show PlayerScreen;

import '../offline/network_watch.dart'
    show listenConnectivity, offlineNetworkOf;
import '../offline/offline_downloads.dart' show OfflineNetwork;

class FilmFirst {
  /// [free]: mobile data is over, and what was put off may be read.
  FilmFirst({
    required this.watching,
    void Function({required bool watching, required bool metered})? tell,
    this.free,
  }) : _tell = tell ?? _core {
    watching.addListener(_say);
    _say();
  }

  /// A film is open in the player, also paused.
  final ValueListenable<bool> watching;
  final VoidCallback? free;
  final void Function({required bool watching, required bool metered}) _tell;
  bool _metered = false;

  static void _core({required bool watching, required bool metered}) {
    try {
      filmFirst(watching: watching, metered: metered);
    } catch (e) {
      debugPrint('Film first not told: $e');
    }
  }

  void _say() => _tell(watching: watching.value, metered: _metered);

  void network(List<ConnectivityResult> connections) {
    final metered = offlineNetworkOf(connections) == OfflineNetwork.metered;
    if (metered == _metered) return;
    _metered = metered;
    _say();
    if (!metered) free?.call();
  }

  void dispose() => watching.removeListener(_say);
}

/// Before the sources are connected; for as long as the app runs.
void watchFilmFirst({required VoidCallback free}) {
  final first = FilmFirst(watching: PlayerScreen.anyOpen, free: free);
  listenConnectivity(first.network, what: 'films');
}
