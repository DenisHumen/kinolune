// SPDX-License-Identifier: MPL-2.0
//
// BUG-081: a film the receiver does not open as a file (MKV over AirPlay)
// given to it as an HLS stream. The core repacks it while it is watched:
// the picture is copied; sound the receiver does not play (DTS, TrueHD) is
// encoded again.

import 'dart:typed_data';

import 'package:pa_core/pa_core.dart';

/// Why a film cannot be repacked.
enum CastStreamRefusal {
  /// The receiver does not play the picture ([CastStreamException.detail]
  /// is its codec).
  video,

  /// It plays none of the sound tracks (the codec of the first one).
  audio,

  /// Anything else: no index, a file of another device, a source that does
  /// not answer.
  file,
}

class CastStreamException implements Exception {
  const CastStreamException(this.refusal, [this.detail = '']);

  final CastStreamRefusal refusal;
  final String detail;

  @override
  String toString() => 'CastStreamException(${refusal.name}, $detail)';
}

/// A film as an HLS stream.
abstract class CastStream {
  /// The playlist the receiver opens; it names `index.m3u8`.
  String get master;

  /// `index.m3u8`; it names `init.mp4` and `<n>.m4s`.
  String get playlist;
  Future<Uint8List> init();
  Future<Uint8List> segment(int n);
  void close();
}

/// Opens what the player would open; throws [CastStreamException].
typedef CastStreamOpener = Future<CastStream> Function(String playbackUri);

Future<CastStream> openCoreCastStream(String playbackUri) async {
  try {
    return _CoreCastStream(await castStreamOpen(url: playbackUri));
  } on CastStreamError catch (e) {
    throw CastStreamException(switch (e.code) {
      'video' => CastStreamRefusal.video,
      'audio' => CastStreamRefusal.audio,
      _ => CastStreamRefusal.file,
    }, e.detail);
  }
}

class _CoreCastStream implements CastStream {
  _CoreCastStream(this._core);

  final CoreCastStream _core;

  @override
  late final String master = _core.master();

  @override
  late final String playlist = _core.playlist();

  @override
  Future<Uint8List> init() => _core.initSegment();

  @override
  Future<Uint8List> segment(int n) => _core.segment(n: n);

  @override
  void close() => _core.dispose();
}
