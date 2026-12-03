// SPDX-License-Identifier: MPL-2.0
//
// `Notifier` (SUB-005, ADR-0136 §2): the one interface every notification
// of the app goes through — the in-app banners of UI-026 (a new movie or
// episode, a title on another device, a finished download, "X is live",
// remote input, a source down) and the system notifications sent from the
// feeds (TWI-035 "the recording is ready").
//
// The local implementation is free forever: banners through the
// [InAppNotices] queue, system notifications through the platform
// notifier (flutter_local_notifications). Push through our backend
// (SUB-013, Kinolune+) does not live here: it is another implementation of
// the core's `Notifier` (pa-runtime), routed by `RoutedNotifier` only while
// `Entitlements` allows `Feature::Push`. Code that notifies never asks
// whether the user pays.

import 'dart:async';

import '../twitch/live_notifications.dart' show LiveAlertInfo, LiveNotifier;
import 'in_app_notices.dart';

/// A notification outside the app (the system tray or notification
/// centre). A tap opens [target]'s channel.
class SystemNotice {
  const SystemNotice({
    required this.kind,
    required this.target,
    required this.title,
    this.body,
  });

  /// What it is about.
  final InAppNoticeKind kind;

  /// What a tap opens and the notification's id.
  final LiveAlertInfo target;

  final String title;
  final String? body;
}

/// Delivers notifications to the user.
abstract interface class Notifier {
  /// Shows [notice] as a banner inside the app (UI-026); false when the
  /// banner queue refused it (a protected library, UI-025).
  bool post(InAppNotice notice);

  /// Shows [notice] as a system notification.
  Future<void> show(SystemNotice notice);
}

/// The free local implementation: banners in [banners], system
/// notifications through [system].
class LocalNotifier implements Notifier {
  LocalNotifier({required this.banners, this.system});

  /// Banners only: system notifications are dropped (a widget without the
  /// app's services, tests).
  LocalNotifier.banners(InAppNotices banners) : this(banners: banners);

  final InAppNotices banners;

  /// The platform notifier (flutter_local_notifications), read at each
  /// call; null drops system notifications.
  final LiveNotifier Function()? system;

  @override
  bool post(InAppNotice notice) => banners.post(notice);

  @override
  Future<void> show(SystemNotice notice) async {
    final platform = system?.call();
    if (platform == null) return;
    await platform.show(notice.target, title: notice.title, body: notice.body);
  }
}
