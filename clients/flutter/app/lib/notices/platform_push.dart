// SPDX-License-Identifier: MPL-2.0
//
// SUB-013: the platform push channels behind [PushTokens] — APNs on iOS
// (AppDelegate), FCM (builds with Google services) and UnifiedPush on
// Android (PushBridge). The channel `app.kinolune/push` gives this device's
// push addresses and the sealed pushes received while the app was closed.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../config.dart';
import 'push_relay.dart';

class PlatformPushTokens implements PushTokens {
  PlatformPushTokens({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('app.kinolune/push') {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;
  final _addresses = StreamController<PushAddress>.broadcast();
  final _messages = StreamController<Map<String, Object?>>.broadcast();

  /// Where the platform has push channels.
  static bool get supported => Platform.isAndroid || Platform.isIOS;

  @override
  Stream<PushAddress> get addresses => _addresses.stream;

  @override
  Stream<Map<String, Object?>> get messages => _messages.stream;

  Future<Object?> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'address':
        final a = call.arguments;
        if (a is Map && a['platform'] is String && a['token'] is String) {
          _addresses.add((
            platform: a['platform'] as String,
            token: a['token'] as String,
          ));
        }
      case 'pending':
        await takePending();
    }
    return null;
  }

  /// Starts the channels and hands out the addresses known already.
  Future<void> start() async {
    try {
      await _channel.invokeMethod<Object?>('register', {
        'fcm': ?AppConfig.fcmOptions,
      });
      final known = await _channel.invokeMapMethod<String, String>(
        'addresses',
      );
      for (final e in (known ?? const <String, String>{}).entries) {
        _addresses.add((platform: e.key, token: e.value));
      }
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    await takePending();
  }

  /// The sealed pushes received meanwhile go to [messages].
  Future<void> takePending() async {
    try {
      final list = await _channel.invokeListMethod<String>('takePending');
      for (final k in list ?? const <String>[]) {
        _messages.add({'k': k});
      }
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }
}
