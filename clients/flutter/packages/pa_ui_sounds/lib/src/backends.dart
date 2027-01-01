// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ui_sound.dart';

/// Plays the sounds on the device (UI-065).
abstract class UiSoundsBackend {
  const UiSoundsBackend();

  /// Whether this platform plays anything at all.
  bool get available;

  /// Loads every file once, ahead of the first sound.
  Future<void> preload();

  /// Plays [variant] (an index into [UiSound.files]) of [sound].
  Future<void> play(UiSound sound, int variant);
}

/// Linux, macOS, iOS, web, tests: nothing.
class NoopUiSoundsBackend extends UiSoundsBackend {
  const NoopUiSoundsBackend();

  @override
  bool get available => false;

  @override
  Future<void> preload() async {}

  @override
  Future<void> play(UiSound sound, int variant) async {}
}

/// The native part of this package: `PaUiSoundsPlugin` on Android
/// (SoundPool, sonification usage, the system «sound effects» switch).
class MethodChannelUiSoundsBackend extends UiSoundsBackend {
  const MethodChannelUiSoundsBackend();

  static const channel = MethodChannel('app.kinolune/ui_sounds');

  @override
  bool get available => true;

  @override
  Future<void> preload() async {
    try {
      await channel.invokeMethod<bool>('load', {
        for (final s in UiSound.values)
          s.name: [for (final f in s.files) UiSound.asset(f)],
      });
    } on MissingPluginException {
      // An embedder without the plugin: stay silent.
    } on PlatformException catch (e) {
      debugPrint('UiSounds: load: ${e.message}');
    }
  }

  @override
  Future<void> play(UiSound sound, int variant) async {
    try {
      await channel.invokeMethod<bool>('play', {
        'sound': sound.name,
        'variant': variant,
      });
    } on MissingPluginException {
      // See [preload].
    } on PlatformException catch (e) {
      debugPrint('UiSounds: ${sound.name}: ${e.message}');
    }
  }
}

/// Windows (DSN-073): the native part mixes with XAudio2 and is given the files
/// themselves, so it does not have to know where the app keeps them.
class BytesUiSoundsBackend extends UiSoundsBackend {
  BytesUiSoundsBackend({AssetBundle? bundle}) : _bundle = bundle;

  final AssetBundle? _bundle;
  Future<bool>? _loaded;

  @override
  bool get available => true;

  @override
  Future<void> preload() => _loaded ??= _load();

  Future<bool> _load() async {
    final bundle = _bundle ?? rootBundle;
    try {
      final files = {
        for (final s in UiSound.values)
          s.name: [
            for (final f in s.files)
              Uint8List.sublistView(
                await bundle.load('packages/pa_ui_sounds/${UiSound.asset(f)}'),
              ),
          ],
      };
      return await MethodChannelUiSoundsBackend.channel.invokeMethod<bool>(
            'load',
            files,
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('UiSounds: load: $e');
      return false;
    }
  }

  @override
  Future<void> play(UiSound sound, int variant) async {
    if (!await (_loaded ??= _load())) return;
    await const MethodChannelUiSoundsBackend().play(sound, variant);
  }
}

/// Records what would be played: for tests.
class FakeUiSoundsBackend extends UiSoundsBackend {
  FakeUiSoundsBackend({this.available = true});

  @override
  final bool available;

  final played = <(UiSound, int)>[];
  var preloads = 0;

  List<UiSound> get sounds => [for (final p in played) p.$1];

  void clear() => played.clear();

  @override
  Future<void> preload() async => preloads++;

  @override
  Future<void> play(UiSound sound, int variant) async =>
      played.add((sound, variant));
}

/// The backend of this platform.
UiSoundsBackend platformUiSoundsBackend() {
  if (kIsWeb) return const NoopUiSoundsBackend();
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => const MethodChannelUiSoundsBackend(),
    TargetPlatform.windows => BytesUiSoundsBackend(),
    _ => const NoopUiSoundsBackend(),
  };
}
