// SPDX-License-Identifier: MPL-2.0
//
// DSN-063: the monitors of a computer and the one the TV mode is shown on
// (docs/design/tv-mode.md 7.4). The runner knows them; so far on Windows.

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class TvDisplay {
  const TvDisplay({
    required this.id,
    required this.width,
    required this.height,
    this.name = '',
    this.primary = false,
    this.current = false,
  });

  /// Of the monitor itself: the same after a restart.
  final String id;

  /// «LG TV»; empty when it has not told.
  final String name;

  /// In pixels.
  final int width, height;
  final bool primary;

  /// The window is on it.
  final bool current;
}

abstract class TvDisplays {
  /// From left to right, as they stand on the desk; one or none: there is
  /// nothing to choose.
  Future<List<TvDisplay>> list();

  /// Moves the window; false: there is no such monitor any more.
  Future<bool> moveTo(String id);

  /// The window goes back to where [moveTo] took it from.
  Future<void> back();

  /// The next start is in the TV mode ([on]) on the monitor [display], null:
  /// where the window is. The runner shows itself there before Dart is.
  Future<void> startsIn({required bool on, String? display});

  /// Called when a monitor is there or gone.
  set onChanged(VoidCallback? changed);
}

class SystemTvDisplays implements TvDisplays {
  SystemTvDisplays() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _changed?.call();
    });
  }

  /// Where the runner can do it; a widget test has no runner.
  static TvDisplays? orNull() =>
      !kIsWeb &&
          Platform.isWindows &&
          !Platform.environment.containsKey('FLUTTER_TEST')
      ? SystemTvDisplays()
      : null;

  static const _channel = MethodChannel('app.kinolune/displays');
  VoidCallback? _changed;

  @override
  set onChanged(VoidCallback? changed) => _changed = changed;

  @override
  Future<List<TvDisplay>> list() async {
    try {
      final list = await _channel.invokeListMethod<Map<Object?, Object?>>(
        'list',
      );
      return [
        for (final d in list ?? const <Map<Object?, Object?>>[])
          if (d case {
            'id': final String id,
            'width': final int width,
            'height': final int height,
          })
            TvDisplay(
              id: id,
              name: (d['name'] as String?) ?? '',
              width: width,
              height: height,
              primary: d['primary'] == true,
              current: d['current'] == true,
            ),
      ];
    } on Exception catch (e) {
      debugPrint('Displays: $e');
      return const [];
    }
  }

  @override
  Future<bool> moveTo(String id) async {
    try {
      return await _channel.invokeMethod<bool>('move', id) ?? false;
    } on Exception catch (e) {
      debugPrint('Displays: $e');
      return false;
    }
  }

  @override
  Future<void> startsIn({required bool on, String? display}) async {
    try {
      await _channel.invokeMethod<void>('start', {
        'on': on,
        'display': display ?? '',
      });
    } on Exception catch (e) {
      debugPrint('Displays: $e');
    }
  }

  @override
  Future<void> back() async {
    try {
      await _channel.invokeMethod<void>('back');
    } on Exception catch (e) {
      debugPrint('Displays: $e');
    }
  }
}
