// SPDX-License-Identifier: MPL-2.0
//
// MUS-010: what DSD files are played as. The core makes a WAV file of a DSF
// or DSDIFF while it is read; libmpv gets its address instead of the file's.

import 'package:flutter/foundation.dart';

/// How a DSD file goes out.
@immutable
class DsdStream {
  const DsdStream({
    required this.dsdRateHz,
    required this.pcmRateHz,
    required this.dop,
  });

  /// 2 822 400 is DSD64.
  final int dsdRateHz;

  /// Rate of the PCM it became, or of the PCM that carries the DSD.
  final int pcmRateHz;

  /// DSD over PCM: the DAC gets the DSD itself.
  final bool dop;

  @override
  bool operator ==(Object other) =>
      other is DsdStream &&
      other.dsdRateHz == dsdRateHz &&
      other.pcmRateHz == pcmRateHz &&
      other.dop == dop;

  @override
  int get hashCode => Object.hash(dsdRateHz, pcmRateHz, dop);

  @override
  String toString() => 'DsdStream($dsdRateHz, $pcmRateHz, dop: $dop)';
}

/// The core's side of it; the app passes `pa_core` (this package does not
/// depend on the core).
abstract interface class DsdStreams {
  /// Where the DSD file [uri] is a WAV file: DoP if the rate it needs is
  /// among [dopRates], else PCM. Null: libmpv gets the file as it is.
  String? url(String uri, {required List<int> dopRates});

  /// What became of the file behind [url]; null until it is open.
  DsdStream? stream(String url);

  /// The system's default output by mpv's name (`audio-device`), and those of
  /// [wanted] it takes for one program alone, with 24 bits or more. Only
  /// Windows has an answer.
  Future<({String device, List<int> rates})> systemRates(List<int> wanted);
}

/// An engine that knows how the playing DSD file goes out.
abstract interface class DsdEngine {
  /// Null for anything that is not DSD, and until the file is open.
  DsdStream? get dsdStream;
}

/// Whether [uri] is a DSD file by its name. A server that hides the name
/// gives what libmpv makes of it.
bool isDsdUri(String uri) {
  final web = uri.startsWith('http://') || uri.startsWith('https://');
  final path = (web ? uri.split(RegExp('[?#]')).first : uri).toLowerCase();
  return path.endsWith('.dsf') || path.endsWith('.dff');
}

/// The PCM rates that carry DSD64, DSD128 and DSD256, of the 44.1 and of the
/// 48 kHz family.
const dopCarrierRates = [176400, 192000, 352800, 384000, 705600, 768000];
