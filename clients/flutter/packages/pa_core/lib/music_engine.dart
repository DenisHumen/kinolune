// SPDX-License-Identifier: MPL-2.0
/// The own music engine of the Rust core (`pa-audio`, MUS-011) through its C
/// interface, `core/crates/pa-frb/src/music_engine.rs`.
///
/// Not a part of `pa_core.dart`: the generated bindings cannot pass the
/// address of a function to Swift, which pulls the samples on its real-time
/// thread. The functions are in the same library as the rest of the core, so
/// there is one core with one state.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

/// The library the package's build hook bundles (its Native Assets id).
const _library = 'package:pa_core/src/rust/frb_generated.io.dart';

@Native<Pointer<Void> Function(Uint32, Uint32)>(
  symbol: 'kinolune_music_new',
  assetId: _library,
)
external Pointer<Void> _new(int sampleRate, int channels);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'kinolune_music_free',
  assetId: _library,
)
external void _free(Pointer<Void> engine);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Size)>(
  symbol: 'kinolune_music_command',
  assetId: _library,
  isLeaf: true,
)
external int _command(Pointer<Void> engine, Pointer<Uint8> json, int length);

@Native<Size Function(Pointer<Void>, Pointer<Uint8>, Size)>(
  symbol: 'kinolune_music_status',
  assetId: _library,
  isLeaf: true,
)
external int _status(Pointer<Void> engine, Pointer<Uint8> buffer, int capacity);

@Native<Pointer<Void> Function(Pointer<Void>)>(
  symbol: 'kinolune_music_output',
  assetId: _library,
)
external Pointer<Void> _output(Pointer<Void> engine);

typedef _Pull = Uint32 Function(Pointer<Void>, Pointer<Float>, Uint32);
typedef _Release = Void Function(Pointer<Void>);

@Native<_Pull>(symbol: 'kinolune_music_pull', assetId: _library)
external int _pull(Pointer<Void> output, Pointer<Float> frames, int count);

@Native<_Release>(symbol: 'kinolune_music_output_release', assetId: _library)
external void _release(Pointer<Void> output);

/// One engine. [dispose] frees it.
class NativeMusicEngine {
  NativeMusicEngine._(this._engine);

  /// An engine that hands out [channels] interleaved channels at
  /// [sampleRate]; throws a [StateError] if it cannot start.
  factory NativeMusicEngine({required int sampleRate, int channels = 2}) {
    final engine = _new(sampleRate, channels);
    if (engine == nullptr) throw StateError('the music engine did not start');
    return NativeMusicEngine._(engine);
  }

  Pointer<Void> _engine;
  Uint8List _buffer = Uint8List(1024);

  Pointer<Void> get _alive => _engine != nullptr
      ? _engine
      : throw StateError('the music engine is disposed');

  /// Carries out a command (the list is in `music_engine.rs`); throws a
  /// [StateError] if the engine refuses it.
  void command(Map<String, Object?> command) {
    final json = utf8.encode(jsonEncode(command));
    final code = _command(_alive, json.address, json.length);
    if (code != 0) throw StateError('${command['cmd']}: refused ($code)');
  }

  /// What is heard now.
  Map<String, Object?> status() {
    final engine = _alive;
    while (true) {
      final length = _status(engine, _buffer.address, _buffer.length);
      if (length <= _buffer.length) {
        final json = utf8.decode(Uint8List.sublistView(_buffer, 0, length));
        return jsonDecode(json) as Map<String, Object?>;
      }
      _buffer = Uint8List(length * 2);
    }
  }

  /// A new reference to the output, for native code that pulls the samples:
  /// `pull(output, frames, count)` until it calls `release(output)`.
  ({int output, int pull, int release}) retainOutput() => (
    output: _output(_alive).address,
    pull: Native.addressOf<NativeFunction<_Pull>>(_pull).address,
    release: Native.addressOf<NativeFunction<_Release>>(_release).address,
  );

  /// Stops and frees the engine; a retained output gives silence then.
  void dispose() {
    if (_engine == nullptr) return;
    _free(_engine);
    _engine = nullptr;
  }
}
