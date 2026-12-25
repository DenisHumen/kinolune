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
//
// The platform notifiers (`LiveNotifier`, `RemoteInputNotifier`) are only
// called from here: the TWI-009 "X is live" controller, its Android
// background check and the phone's "type on the TV" notice (UI-027) hand
// their notices to a `Notifier` too (`notifier_test.dart` keeps it so).

import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;

import '../sync/remote_input.dart' show RemoteInputNotifier;
import '../twitch/live_notifications.dart'
    show LiveAlertInfo, LiveNotice, LiveNotifier, RichLiveNotifier;
import 'in_app_notices.dart';

/// The buttons of a [TitleNotice].
enum TitleButtons {
  none,

  /// «In an hour»: no TV in the family.
  later,

  /// «On the TV» and «In an hour».
  tvAndLater,
}

/// A notification about titles of the library (EXT-003): a download that is
/// ready, the next episode of a show.
@immutable
class TitleNotice {
  const TitleNotice({
    required this.id,
    required this.title,
    this.body,
    required this.payload,
    this.buttons = TitleButtons.none,
    this.quiet = false,
  });

  /// A new notice with the id of an older one takes its place.
  final int id;
  final String title;
  final String? body;

  /// The link a tap opens.
  final String payload;
  final TitleButtons buttons;

  /// The quiet hours: no sound, the screen stays off.
  final bool quiet;
}

/// A platform that shows [TitleNotice]s (iOS).
abstract interface class TitleNotifier {
  /// The user has allowed notifications; never asks.
  Future<bool> mayShow();

  Future<void> showTitle(TitleNotice notice);
}

/// A notification outside the app (the system tray or notification
/// centre). A tap opens [target]'s channel.
class SystemNotice {
  const SystemNotice({
    required this.kind,
    this.target,
    required this.title,
    this.body,
    this.live,
    this.item,
  });

  /// What it is about.
  final InAppNoticeKind kind;

  /// What a tap opens and the notification's id; null for a notice of
  /// its own kind with one fixed id ([InAppNoticeKind.remoteInput]).
  final LiveAlertInfo? target;

  final String title;
  final String? body;

  /// The whole "X is live" notice (TWI-050: frame, buttons, group, quiet
  /// hours) for a platform that can show it; others get [title] and
  /// [body].
  final LiveNotice? live;

  /// The whole notice about a title (EXT-003); only for a [TitleNotifier].
  final TitleNotice? item;
}

/// Delivers notifications to the user.
abstract interface class Notifier {
  /// Shows [notice] as a banner inside the app (UI-026); false when the
  /// banner queue refused it (a protected library, UI-025).
  bool post(InAppNotice notice);

  /// Shows [notice] as a system notification.
  Future<void> show(SystemNotice notice);

  /// Takes back the system notification of [kind] (a remote input request
  /// that was answered elsewhere).
  Future<void> cancel(InAppNoticeKind kind);

  /// Readies system notifications of [kind] and asks for the permission
  /// where needed (call it while the user looks); false when they cannot
  /// be shown.
  Future<bool> prepare(InAppNoticeKind kind);
}

/// The free local implementation: banners in [banners], system
/// notifications through [system] ([remoteInput] for the remote input
/// kind).
class LocalNotifier implements Notifier {
  LocalNotifier({required this.banners, this.system, this.remoteInput});

  /// Banners only: system notifications are dropped (a widget without the
  /// app's services, tests).
  LocalNotifier.banners(InAppNotices banners) : this(banners: banners);

  final InAppNotices banners;

  /// The platform notifier (flutter_local_notifications), read at each
  /// call; null drops system notifications.
  final LiveNotifier Function()? system;

  /// The phone's "type on the TV" notifier (UI-027), read at each call;
  /// null where phones do not run the app.
  final RemoteInputNotifier? Function()? remoteInput;

  @override
  bool post(InAppNotice notice) => banners.post(notice);

  @override
  Future<void> show(SystemNotice notice) async {
    if (notice.kind == InAppNoticeKind.remoteInput) {
      await remoteInput?.call()?.show(
        title: notice.title,
        body: notice.body ?? '',
      );
      return;
    }
    final platform = system?.call();
    if (platform == null) return;
    if (notice.item case final item?) {
      if (platform case final TitleNotifier titles) {
        if (await titles.mayShow()) await titles.showTitle(item);
      }
      return;
    }
    if (notice.live case final live? when platform is RichLiveNotifier) {
      await platform.showNotice(live);
      return;
    }
    final target = notice.target ?? notice.live?.alerts.first;
    if (target == null) return;
    await platform.show(target, title: notice.title, body: notice.body);
  }

  @override
  Future<void> cancel(InAppNoticeKind kind) async {
    if (kind == InAppNoticeKind.remoteInput) {
      await remoteInput?.call()?.cancel();
    }
  }

  @override
  Future<bool> prepare(InAppNoticeKind kind) async {
    if (kind == InAppNoticeKind.remoteInput) {
      final platform = remoteInput?.call();
      if (platform == null) return false;
      await platform.ensurePermission();
      return true;
    }
    return await system?.call().init() ?? false;
  }
}
