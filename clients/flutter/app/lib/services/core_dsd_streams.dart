// SPDX-License-Identifier: MPL-2.0
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_player/pa_player.dart' show DsdStream, DsdStreams;

/// MUS-010: `pa_core`'s DSD files as `pa_player` wants them.
class CoreDsdStreams implements DsdStreams {
  const CoreDsdStreams();

  @override
  String? url(String uri, {required List<int> dopRates}) =>
      core.dsdStreamUrl(uri: uri, dopRates: dopRates);

  @override
  DsdStream? stream(String url) => switch (core.dsdStreamInfo(url: url)) {
    final s? => DsdStream(
      dsdRateHz: s.dsdRateHz,
      pcmRateHz: s.pcmRateHz,
      dop: s.dop,
    ),
    null => null,
  };

  @override
  Future<({String device, List<int> rates})> systemRates(
    List<int> wanted,
  ) async {
    final found = await core.exclusiveOutputRates(wanted: wanted);
    return (device: 'wasapi/${found.device}', rates: found.rates);
  }
}
