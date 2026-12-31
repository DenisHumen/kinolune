// SPDX-License-Identifier: MPL-2.0
//
// SUB-043: «Новое устройство: MacBook Air. Это вы?» as a system notification
// while the app runs behind other windows; in front [FamilyJoinHost] asks
// itself. A tap opens the app, where the question waits. In a restricted
// profile nothing is told.

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import 'device_sync.dart';

/// The notification id: one at a time, a newer one replaces it.
const kJoinNoticeId = 0x0F4A1173;

class JoinNotices {
  JoinNotices({
    required this.sync,
    required this.inFront,
    required this.mayTell,
    required this.showRequest,
    required this.showNews,
  });

  final DeviceSync sync;
  final bool Function() inFront;

  /// Whether a grown-up uses this device now.
  final bool Function() mayTell;
  final Future<void> Function(FamilyJoinRequest request) showRequest;
  final Future<void> Function(NewFamilyDevice device) showNews;

  final _told = <String>{};
  StreamSubscription<SyncEvent>? _sub;

  void start() {
    if (_sub != null || !sync.available) return;
    _sub = sync.events.listen((e) {
      switch (e.kind) {
        case SyncEventKind.joinRequests:
          unawaited(_requests());
        case SyncEventKind.newDevices:
          unawaited(_news());
        default:
      }
    }, onError: (_) {});
  }

  void stop() {
    unawaited(_sub?.cancel());
    _sub = null;
  }

  bool get _quiet => inFront() || !mayTell();

  Future<void> _requests() async {
    if (_quiet) return;
    try {
      for (final r in await sync.joinRequests()) {
        if (_told.add('ask/${r.ask}')) await showRequest(r);
      }
    } catch (e) {
      debugPrint('Join request not told: $e');
    }
  }

  Future<void> _news() async {
    if (_quiet) return;
    try {
      for (final d in await sync.newDevices()) {
        if (_told.add('new/${d.deviceId}')) await showNews(d);
      }
    } catch (e) {
      debugPrint('New device not told: $e');
    }
  }
}
