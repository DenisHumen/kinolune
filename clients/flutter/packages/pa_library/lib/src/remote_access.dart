// SPDX-License-Identifier: MPL-2.0

import 'models.dart';

/// How a file of the user's own Kinolune server plays now (SRV-013).
class RelayPlay {
  const RelayPlay({required this.relayed, this.maxBitrateKbps, this.uri});

  /// The server is reached through a relay now (outside the home).
  final bool relayed;

  /// The bit rate cap of that way, kbit/s.
  final int? maxBitrateKbps;

  /// What to play instead of the file: the server's copy at the cap, when
  /// it is ready (otherwise the original plays and the server makes the
  /// copy for the next time).
  final String? uri;
}

/// The way to the own server now.
class ServerWay {
  const ServerWay({required this.away, this.kbps, this.known = true});

  /// Not in the home network.
  final bool away;

  /// False while the connection is lost: [away] says nothing then (BUG-791).
  final bool known;

  /// How fast the server has been sending lately, kbit/s; null unknown.
  final int? kbps;
}

/// A film the own server can make in a lower quality while it plays
/// (SRV-031).
abstract interface class LiveQuality {
  /// Bit rate of the file itself, kbit/s; null unknown.
  int? get fileKbps;

  /// Asks nothing over the network.
  Future<ServerWay> way();

  /// The playlist at [kbps] with the audio track at [audio] (position among
  /// the audio tracks of the file; the default one without) and the text of
  /// the subtitles at [subtitle] (position among those inside the file).
  Future<String?> playlist(int kbps, {int? audio, int? subtitle});
}

/// A library that reaches the user's own server from outside the home
/// (SRV-013): through the home network, a direct address or a relay.
abstract interface class LibraryRemoteAccess {
  /// For [item] on the own server reached through a relay: the cap and
  /// the server's copy at it; null for other items or a direct way.
  Future<RelayPlay?> relayPlay(LibraryItem item);

  /// The other qualities of [item], when it is on the own server
  /// (SRV-031); null for other items.
  Future<LiveQuality?> liveQuality(LibraryItem item);

  /// The device changed networks: the next read chooses its way again.
  Future<void> networkChanged();
}
