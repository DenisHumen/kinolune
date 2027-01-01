// SPDX-License-Identifier: MPL-2.0
//
// SRV-031: the qualities of a film from the user's own server for the
// player ([QualitySource]). The server is asked for the playlist before the
// player opens it: a server with no free place to make it says so here, and
// the film goes on as it is. An answer that did not come is no refusal: it
// throws, and the player asks again soon (BUG-791).

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pa_player/pa_player.dart' show QualityLink, QualitySource;

import '../integration/library.dart';

/// The qualities of [item]; null when it is not on the own server or the
/// library cannot tell.
Future<QualitySource?> serverQualityOf(
  Library library,
  LibraryItem item,
) async {
  if (library is! LibraryRemoteAccess) return null;
  try {
    final live = await (library as LibraryRemoteAccess).liveQuality(item);
    return live == null ? null : ServerQuality(live);
  } catch (e) {
    debugPrint('Qualities of ${item.id} not known: $e');
    return null;
  }
}

class ServerQuality implements QualitySource {
  ServerQuality(this._live, {this.answers = _answers});

  final LiveQuality _live;

  /// Whether the playlist at the address can be read; throws when the server
  /// was not reached.
  final Future<bool> Function(String uri) answers;

  @override
  int? get fileKbps => _live.fileKbps;

  @override
  Future<QualityLink> link() async {
    final w = await _live.way();
    return QualityLink(away: w.away, kbps: w.kbps, known: w.known);
  }

  @override
  Future<String?> uriAt(int kbps, {int? audio, int? subtitle}) async {
    final uri = await _live.playlist(kbps, audio: audio, subtitle: subtitle);
    return uri != null && await answers(uri) ? uri : null;
  }

  static Future<bool> _answers(String uri) async {
    final client = HttpClient();
    try {
      final response = await client
          .getUrl(Uri.parse(uri))
          .then((r) => r.close())
          .timeout(const Duration(seconds: 15));
      await response.drain<void>().timeout(const Duration(seconds: 15));
      // The loopback proxy says these for a lost connection as well: 502 is
      // also a server that has no free place, so the player asks only a few
      // times.
      if (const {
        HttpStatus.badGateway,
        HttpStatus.serviceUnavailable,
        HttpStatus.gatewayTimeout,
      }.contains(response.statusCode)) {
        throw HttpException('status ${response.statusCode}');
      }
      return response.statusCode == HttpStatus.ok;
    } catch (e) {
      // Never the address: it holds the token of the loopback proxy.
      debugPrint('Lower quality not reached: ${e.runtimeType}');
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}
