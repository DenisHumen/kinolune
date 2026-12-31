// SPDX-License-Identifier: MPL-2.0
//
// UI-035: «Поделиться → Kinolune» on Android (ShareBridge.kt, channel
// `app.kinolune/share`). Another app shares photos or videos; the platform
// copies them into the app's cache and hands the paths here; the shell
// uploads them to «Личное». iOS needs a Share Extension target and an App
// Group (signing), which this repository does not build yet (ADR-0110).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _shareChannel = MethodChannel('app.kinolune/share');

/// Receives shared files and hands their local paths to [onShared].
class ShareIntake {
  ShareIntake({
    required this.onShared,
    this.onFailed,
    this.channel = _shareChannel,
  });

  final Future<void> Function(List<String> paths) onShared;

  /// How many of the shared files could not be taken: the device is full, or
  /// the other app gave no right to read them (BUG-463).
  final void Function(int count)? onFailed;
  final MethodChannel channel;
  bool _disposed = false;

  /// Whose handler the channel has now. On a profile switch the new shell
  /// starts before the old one is disposed (BUG-271, as in `LaunchLinks`).
  static ShareIntake? _current;

  /// Listens for shares and takes one that started the app.
  Future<void> start() async {
    _current = this;
    channel.setMethodCallHandler(_onCall);
    try {
      final first = await channel.invokeListMethod<String>('take');
      // The system has given them away: when this shell went away meanwhile,
      // the next one gets them.
      if (first != null && first.isNotEmpty) {
        final to = _disposed ? _current : this;
        if (to != null) unawaited(to.onShared(first));
      }
      final failed = await channel.invokeMethod<int>('takeFailed');
      if (failed != null && failed > 0) {
        (_disposed ? _current : this)?.onFailed?.call(failed);
      }
    } on MissingPluginException {
      return;
    } on PlatformException catch (e) {
      debugPrint('Share intake unavailable: $e');
    }
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method == 'shared' && call.arguments is List && !_disposed) {
      final paths = [
        for (final p in call.arguments as List)
          if (p is String) p,
      ];
      if (paths.isNotEmpty) unawaited(onShared(paths));
      return true;
    }
    if (call.method == 'failed' && call.arguments is int && !_disposed) {
      onFailed?.call(call.arguments as int);
      return true;
    }
    throw MissingPluginException();
  }

  void dispose() {
    _disposed = true;
    if (!identical(_current, this)) return;
    _current = null;
    channel.setMethodCallHandler(null);
  }
}
