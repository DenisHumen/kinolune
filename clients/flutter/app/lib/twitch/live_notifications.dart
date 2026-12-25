// SPDX-License-Identifier: MPL-2.0
//
// "X is live" notifications without any cloud (TWI-009). The core
// (pa-twitch-live) watches the favourites: EventSub WebSocket for about ten
// channels (Twitch's cost budget), polling of GET /streams for the rest,
// one notification per broadcast. This file is the app side: which channels
// are watched (favourites with their bell on), the device's power state,
// and showing the notification. Platform plumbing (the notification plugin,
// Android WorkManager) is in live_notifications_platform.dart.
//
// What each platform can do (also said in Settings):
// - Desktop (Linux, Windows, macOS): a background thread while the app
//   runs, tray-less; ≤ 2 minutes after the start of a broadcast.
// - Android: the same while the app process lives; after Android stops it,
//   a WorkManager check at best every 15 minutes, later in Doze or battery
//   saver. No foreground service: a permanent notification for this is not
//   worth it.
// - iOS (later): only while the app is open, or BGAppRefresh when iOS
//   decides.
//
// The watcher has two consumers (ADR-0071). The notify consumer (the
// favourites' bells) is profile-gated: nothing for a restricted (kid)
// profile. The record consumer (TWI-019: channels with a record rule of any
// profile) belongs to the household and keeps the watcher running whatever
// profile is on screen; a profile switch never stops it.
//
// TWI-050 made the notification richer, still without any cloud: the
// stream's current frame, its title and category, a "Watch" button that
// opens the stream in the app (a `kinolune://twitch/live/<login>` link),
// "Mute channel" (turns the favourite's bell off), one grouped
// notification when several channels go live together (one poll, or within
// [kLiveGroupWindow]) and quiet hours, during which notifications still
// arrive but silently. Pushes through our server stay Kinolune+ (SUB-013).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;

import '../l10n/l10n.dart';
import '../notices/in_app_notices.dart';
import '../notices/notifier.dart';
import '../services/notification_taps.dart' show kNotificationActionParam;
import '../services/preferences.dart';
import 'twitch_service.dart';

/// A channel the core watches.
@immutable
class LiveWatch {
  const LiveWatch({
    required this.userId,
    required this.login,
    required this.displayName,
    required this.notify,
  });

  final String userId;
  final String login;
  final String displayName;

  /// Its bell is on.
  final bool notify;

  @override
  bool operator ==(Object other) =>
      other is LiveWatch &&
      other.userId == userId &&
      other.login == login &&
      other.displayName == displayName &&
      other.notify == notify;

  @override
  int get hashCode => Object.hash(userId, login, displayName, notify);
}

/// Power state: sets the polling interval (60 s, 90 s, 5 min).
enum LivePower { plugged, battery, saver }

/// An "X is live" notification.
@immutable
class LiveAlertInfo {
  const LiveAlertInfo({
    required this.userId,
    required this.login,
    required this.displayName,
    required this.streamId,
    required this.startedAt,
    required this.detectedAt,
    required this.source,
    this.title,
    this.gameName,
  });

  final String userId;
  final String login;
  final String displayName;
  final String streamId;
  final String? title;
  final String? gameName;
  final DateTime startedAt;
  final DateTime detectedAt;

  /// `eventsub` or `polling`.
  final String source;

  /// Delay between the start and the notification.
  Duration get delay => detectedAt.difference(startedAt);
}

/// Health of the watcher (Settings).
@immutable
class LiveStatusInfo {
  const LiveStatusInfo({
    required this.eventsub,
    required this.eventsubChannels,
    required this.polledOnly,
    required this.nextPollSecs,
    this.budgetHit = false,
    this.pollErrors = 0,
    this.lastError,
  });

  /// `off`, `connecting`, `connected`, `reconnecting`, `stopped`.
  final String eventsub;
  final int eventsubChannels;
  final int polledOnly;
  final int nextPollSecs;
  final bool budgetHit;
  final int pollErrors;
  final String? lastError;
}

/// One event of a [LiveEventSource].
@immutable
class LiveEvent {
  const LiveEvent.alert(LiveAlertInfo this.alert) : status = null;
  const LiveEvent.status(LiveStatusInfo this.status) : alert = null;

  final LiveAlertInfo? alert;
  final LiveStatusInfo? status;
}

/// The core's watcher (or a fake in tests).
abstract interface class LiveEventSource {
  /// Starts watching; the stream ends after [stop].
  Stream<LiveEvent> start(List<LiveWatch> channels, LivePower power);
  void update(List<LiveWatch> channels);
  void setPower(LivePower power);
  void pollNow();
  void stop();
}

/// Shows notifications (the plugin, or a recorder in tests).
abstract interface class LiveNotifier {
  /// Prepares the plugin and asks for the permission where needed; false
  /// if notifications cannot be shown.
  Future<bool> init();

  Future<void> show(LiveAlertInfo alert, {required String title, String? body});
}

/// Shows nothing (tests, platforms without notifications).
class NoLiveNotifier implements LiveNotifier {
  const NoLiveNotifier();

  @override
  Future<bool> init() async => false;

  @override
  Future<void> show(
    LiveAlertInfo alert, {
    required String title,
    String? body,
  }) async {}
}

/// Texts of a notification in the UI language.
typedef LiveTexts = ({String title, String? body}) Function(LiveAlertInfo);

/// The texts of a notification in [l10n].
({String title, String? body}) liveTexts(
  AppLocalizations l10n,
  LiveAlertInfo a,
) {
  final title = l10n.twitchLiveNotificationTitle(a.displayName);
  final parts = [?a.title, ?a.gameName].where((s) => s.isNotEmpty).toList();
  return (title: title, body: parts.isEmpty ? null : parts.join(' · '));
}

/// Favourites with a known user id, as watched channels.
List<LiveWatch> watchedChannels(TwitchService twitch) => [
  for (final f in twitch.favorites)
    if (f.userId case final id?)
      LiveWatch(
        userId: id,
        login: f.login,
        displayName: f.displayName ?? f.login,
        notify: f.notify,
      ),
];

bool _always() => true;

// ---------------------------------------------------------------- TWI-050

/// Alerts this close together make one grouped notification: a poll of
/// `GET /streams` delivers its broadcasts within a second, EventSub ones
/// that start together within a minute.
const kLiveGroupWindow = Duration(minutes: 1);

/// Preference key of the quiet hours ([LiveQuietHours.encode]).
const kLiveQuietHoursKey = 'twitch_live_quiet_hours';

/// Action of the "Watch" button (also a plain tap).
const kLiveActionWatch = 'watch';

/// Action of the "Mute channel" button.
const kLiveActionMute = 'mute';

/// Hours during which live notifications arrive silently (no sound, no
/// pop-up): the shade still has them. [from] and [to] are minutes after
/// midnight, local time; a span over midnight (23:00–08:00) is the usual.
@immutable
class LiveQuietHours {
  const LiveQuietHours({this.on = false, this.from = 23 * 60, this.to = 8 * 60})
    : assert(from >= 0 && from < 24 * 60 && to >= 0 && to < 24 * 60);

  final bool on;
  final int from;
  final int to;

  static const off = LiveQuietHours();

  /// Whether [local] (a local time) is inside the quiet hours. Equal [from]
  /// and [to] is an empty span.
  bool covers(DateTime local) {
    if (!on || from == to) return false;
    final m = local.hour * 60 + local.minute;
    return from < to ? m >= from && m < to : m >= from || m < to;
  }

  LiveQuietHours copyWith({bool? on, int? from, int? to}) => LiveQuietHours(
    on: on ?? this.on,
    from: from ?? this.from,
    to: to ?? this.to,
  );

  /// `1,1380,480`: on, from, to.
  String encode() => '${on ? 1 : 0},$from,$to';

  /// [encode]'s text back; [off] for anything else.
  static LiveQuietHours parse(String? raw) {
    final p = (raw ?? '').split(',').map(int.tryParse).toList();
    if (p.length != 3 || p.any((v) => v == null)) return off;
    final (on, from, to) = (p[0]!, p[1]!, p[2]!);
    bool ok(int m) => m >= 0 && m < 24 * 60;
    if (!ok(from) || !ok(to)) return off;
    return LiveQuietHours(on: on == 1, from: from, to: to);
  }

  @override
  bool operator ==(Object other) =>
      other is LiveQuietHours &&
      other.on == on &&
      other.from == from &&
      other.to == to;

  @override
  int get hashCode => Object.hash(on, from, to);
}

/// The stream's current frame on Twitch's CDN, the one the app shows on its
/// cards (TWI-043): a fixed URL whose picture changes, so [at] versions it.
String liveFrameUrl(String login, {DateTime? at, int width = 640}) {
  final height = width * 9 ~/ 16;
  final url =
      'https://static-cdn.jtvnw.net/previews-ttv/live_user_'
      '${login.toLowerCase()}-${width}x$height.jpg';
  if (at == null) return url;
  return '$url?v=${at.millisecondsSinceEpoch ~/ 60000}';
}

/// What one system notification shows: one broadcast, or several grouped.
@immutable
class LiveNotice {
  const LiveNotice({
    required this.id,
    required this.alerts,
    required this.title,
    required this.lines,
    this.body,
    this.category,
    this.quiet = false,
    this.frameUrl,
  });

  /// Notification id: a later [LiveNotice] with the same id replaces this
  /// one (a single that became a group keeps its place).
  final int id;

  /// The broadcasts, oldest first; never empty.
  final List<LiveAlertInfo> alerts;

  final String title;

  /// The stream's title (one) or the channels' names (a group).
  final String? body;

  /// The category (game) of one broadcast.
  final String? category;

  /// A group's lines: "Name — title".
  final List<String> lines;

  /// Inside the quiet hours: no sound, no pop-up.
  final bool quiet;

  /// The frame to download and show (the first broadcast's).
  final String? frameUrl;

  bool get grouped => alerts.length > 1;

  /// The link of a tap: the stream of one, Home's live shelf for a group.
  String get payload => grouped
      ? liveGroupLink([for (final a in alerts) a.login])
      : liveWatchLink(alerts.single.login);
}

/// `kinolune://twitch/live/<login>`: the same link Watch Next cards and the
/// command line use (UI-022), so any tap handler opens the stream.
String liveWatchLink(String login) => Uri(
  scheme: 'kinolune', // l10n-ignore
  host: 'twitch',
  pathSegments: ['live', login.toLowerCase()],
).toString();

/// `kinolune://twitch/live?c=a,b`: several channels went live.
String liveGroupLink(List<String> logins) => Uri(
  scheme: 'kinolune', // l10n-ignore
  host: 'twitch',
  pathSegments: const ['live'],
  queryParameters: {'c': logins.map((l) => l.toLowerCase()).join(',')},
).toString();

final _login = RegExp(r'^[a-z0-9_]{1,25}$');

/// What a tap on a live notification (or one of its buttons) asks for.
sealed class LiveNotificationLink {
  const LiveNotificationLink();

  /// Parses a notification's [payload] and the [actionId] of the button
  /// pressed (null for a tap on the notification itself). The older
  /// `twitch/channel/<login>` payload (TWI-009) is a channel page and not
  /// ours: null, as for anything else.
  static LiveNotificationLink? parse(String payload, {String? actionId}) {
    final u = Uri.tryParse(payload.trim());
    if (u == null || u.scheme != 'kinolune' || u.host != 'twitch') {
      return null;
    }
    final seg = u.pathSegments.where((s) => s.isNotEmpty).toList();
    if (seg.isEmpty || seg.first != 'live') return null;
    // The button, when the tap router carried it in the link
    // ([NotificationTaps.handleResponse]).
    actionId ??= u.queryParameters[kNotificationActionParam];
    if (seg.length == 2) {
      final login = seg[1].toLowerCase();
      if (!_login.hasMatch(login)) return null;
      return actionId == kLiveActionMute
          ? LiveMuteLink(login)
          : LiveWatchLink(login);
    }
    if (seg.length != 1) return null;
    final logins = (u.queryParameters['c'] ?? '')
        .split(',')
        .map((l) => l.trim().toLowerCase())
        .where(_login.hasMatch)
        .toList();
    if (logins.isEmpty) return null;
    // "Watch" on a group: the first channel; a tap: all of them on Home.
    return actionId == kLiveActionWatch
        ? LiveWatchLink(logins.first)
        : LiveGroupLink(logins);
  }
}

/// Open the live stream of [login] in the app's player.
class LiveWatchLink extends LiveNotificationLink {
  const LiveWatchLink(this.login);
  final String login;

  @override
  bool operator ==(Object other) =>
      other is LiveWatchLink && other.login == login;

  @override
  int get hashCode => login.hashCode;
}

/// Turn the bell of [login] off.
class LiveMuteLink extends LiveNotificationLink {
  const LiveMuteLink(this.login);
  final String login;

  @override
  bool operator ==(Object other) =>
      other is LiveMuteLink && other.login == login;

  @override
  int get hashCode => login.hashCode;
}

/// Several channels are live: Home, where "Live now" lists them (TWI-046).
class LiveGroupLink extends LiveNotificationLink {
  const LiveGroupLink(this.logins);
  final List<String> logins;

  @override
  bool operator ==(Object other) =>
      other is LiveGroupLink && listEquals(other.logins, logins);

  @override
  int get hashCode => Object.hashAll(logins);
}

/// Notification id of a broadcast (and of the group it starts): stable,
/// 31-bit.
int liveNoticeId(String streamId) {
  var h = 0x811c9dc5;
  for (final c in utf8.encode(streamId)) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return h;
}

/// The notification of [alerts] (oldest first) in [l10n]; [now] versions
/// the frame and decides the quiet hours.
LiveNotice liveNoticeOf(
  AppLocalizations l10n,
  List<LiveAlertInfo> alerts, {
  required DateTime now,
  LiveQuietHours quietHours = LiveQuietHours.off,
}) {
  assert(alerts.isNotEmpty);
  final first = alerts.first;
  final quiet = quietHours.covers(now.toLocal());
  final frame = liveFrameUrl(first.login, at: now);
  String? nonEmpty(String? s) => s == null || s.trim().isEmpty ? null : s;
  if (alerts.length == 1) {
    return LiveNotice(
      id: liveNoticeId(first.streamId),
      alerts: List.unmodifiable(alerts),
      title: l10n.twitchLiveNotificationTitle(first.displayName),
      body: nonEmpty(first.title),
      category: nonEmpty(first.gameName),
      lines: const [],
      quiet: quiet,
      frameUrl: frame,
    );
  }
  return LiveNotice(
    id: liveNoticeId(first.streamId),
    alerts: List.unmodifiable(alerts),
    title: l10n.twitchLiveNotificationGroupTitle(alerts.length),
    body: alerts.map((a) => a.displayName).join(', '),
    lines: [
      for (final a in alerts)
        switch (nonEmpty(a.title)) {
          final t? => l10n.twitchLiveNotificationGroupLine(a.displayName, t),
          null => a.displayName,
        },
    ],
    quiet: quiet,
    frameUrl: frame,
  );
}

/// One notification per batch: what a background check found together is
/// one [LiveNotice] (grouped when more than one).
List<LiveNotice> liveNoticesOf(
  AppLocalizations l10n,
  List<LiveAlertInfo> alerts, {
  required DateTime now,
  LiveQuietHours quietHours = LiveQuietHours.off,
}) => alerts.isEmpty
    ? const []
    : [liveNoticeOf(l10n, alerts, now: now, quietHours: quietHours)];

/// A [LiveNotifier] that can show the whole [LiveNotice]: frame, buttons,
/// group, quiet. Others get the title and body through [LiveNotifier.show].
abstract interface class RichLiveNotifier implements LiveNotifier {
  Future<void> showNotice(LiveNotice notice);
}

/// Runs the watcher while notifications are on and someone is watchable,
/// or while a record rule exists, and turns its alerts into notifications.
class LiveNotificationController extends ChangeNotifier {
  LiveNotificationController({
    required this.twitch,
    required this.preferences,
    required this.notifier,
    required this.sourceFor,
    required this.texts,
    this.appNotifier,
    bool Function()? notifyAllowed,
    AppLocalizations Function()? l10n,
    DateTime Function()? clock,
    this.groupWindow = kLiveGroupWindow,
  }) : notifyAllowed = notifyAllowed ?? _always,
       l10n = l10n ?? _english,
       clock = clock ?? DateTime.now;

  static AppLocalizations _english() =>
      lookupAppLocalizations(const Locale('en'));

  final TwitchService twitch;
  final Preferences preferences;

  /// The platform notifier: only [LocalNotifier] calls it.
  final LiveNotifier notifier;

  /// The app's [Notifier] (SUB-005), read at each notice; null hands the
  /// notices to a [LocalNotifier] over [notifier].
  final Notifier Function()? appNotifier;
  late final Notifier _local = LocalNotifier(
    banners: InAppNotices(),
    system: () => notifier,
  );
  Notifier get _out => appNotifier?.call() ?? _local;

  /// The watcher for the current sign-in; null when there is none (no
  /// client id, signed out).
  final LiveEventSource? Function() sourceFor;
  final LiveTexts texts;

  /// The notify consumer's profile gate: false while the active profile may
  /// not get "X is live" notifications (a kid profile, UI-015). The record
  /// consumer never asks it (ADR-0071).
  final bool Function() notifyAllowed;

  /// Strings of grouped notifications in the UI language (TWI-050).
  final AppLocalizations Function() l10n;

  /// Wall clock: the group window and the quiet hours (fake in tests).
  final DateTime Function() clock;

  /// Alerts within this of the first of a batch join its notification.
  final Duration groupWindow;

  LiveQuietHours _quietHours = LiveQuietHours.off;
  List<LiveAlertInfo> _batch = const [];
  DateTime? _batchStart;

  bool _enabled = true;
  bool _ready = false;
  bool _permitted = false;
  LivePower get power => _power;
  LivePower _power = LivePower.plugged;
  LiveEventSource? _source;
  StreamSubscription<LiveEvent>? _sub;
  List<LiveWatch> _channels = const [];
  LiveStatusInfo? _status;
  final List<LiveAlertInfo> _shown = [];
  bool _disposed = false;

  /// The system is asking the user whether notifications may be shown: one
  /// watcher waits for the answer, and looks at everything again then.
  bool _asking = false;

  /// Counts the sign-ins: a watcher made for an earlier one is not started.
  int _signIn = 0;
  void _listener() => unawaited(_sync());

  /// Notifications on (Settings); on by default.
  bool get enabled => _enabled;

  /// The watcher runs.
  bool get running => _source != null;

  /// The system lets us show notifications.
  bool get permitted => _permitted;

  LiveStatusInfo? get status => _status;

  /// Notifications shown in this session, newest last.
  List<LiveAlertInfo> get shown => List.unmodifiable(_shown);

  /// Quiet hours: notifications arrive silently (TWI-050).
  LiveQuietHours get quietHours => _quietHours;

  Future<void> setQuietHours(LiveQuietHours hours) async {
    if (hours == _quietHours) return;
    _quietHours = hours;
    await preferences.write(
      kLiveQuietHoursKey,
      hours == LiveQuietHours.off ? null : hours.encode(),
    );
    notifyListeners();
  }

  /// "Mute channel" of a notification: the favourite's bell goes off, as
  /// on the channel page; the core stops announcing it.
  Future<void> muteChannel(String login) =>
      twitch.setNotify(login.toLowerCase(), false);

  Future<void> init() async {
    _enabled =
        await preferences.read(Preferences.twitchLiveNotifications) != 'false';
    _quietHours = LiveQuietHours.parse(
      await preferences.read(kLiveQuietHoursKey),
    );
    _ready = true;
    twitch.addListener(_listener);
    await _sync();
  }

  Future<void> setEnabled(bool on) async {
    _enabled = on;
    await preferences.write(
      Preferences.twitchLiveNotifications,
      on ? null : 'false',
    );
    await _sync();
    notifyListeners();
  }

  /// The device's power state changed.
  void setPower(LivePower power) {
    if (power == _power) return;
    _power = power;
    _source?.setPower(power);
  }

  /// The app came back to the foreground: check now.
  void resumed() => _source?.pollNow();

  /// The sign-in changed: a new watcher for the new token.
  Future<void> restart() async {
    _signIn++;
    _stop();
    await _sync();
  }

  /// Another profile is active: the notify consumer re-reads its gate and
  /// the favourites; the watcher keeps running for the record rules
  /// (ADR-0071), it is stopped only when nothing is left to watch.
  Future<void> profileChanged() => _sync();

  List<LiveWatch> _recording = const [];

  /// Channels with an enabled record rule of any profile (TWI-019, full
  /// builds): the watcher also runs for them, with notifications off and
  /// whatever profile is active, because the core starts their recordings
  /// from its `stream.online` events.
  Set<String> get recordingChannels => {for (final c in _recording) c.userId};

  Future<void> setRecordingChannels(List<LiveWatch> channels) async {
    final next = [
      for (final c in channels)
        LiveWatch(
          userId: c.userId,
          login: c.login,
          displayName: c.displayName,
          notify: false,
        ),
    ];
    if (listEquals(next, _recording)) return;
    _recording = List.unmodifiable(next);
    await _sync();
  }

  /// The notify consumer may show alerts now.
  bool get _alerts => _enabled && notifyAllowed();

  /// What the core watches: the favourites while alerts are allowed, plus
  /// the record channels (silent unless also a favourite with its bell).
  List<LiveWatch> _wanted() {
    final favourites = _alerts ? watchedChannels(twitch) : const <LiveWatch>[];
    final ids = {for (final f in favourites) f.userId};
    return [
      ...favourites,
      for (final r in _recording)
        if (!ids.contains(r.userId)) r,
    ];
  }

  Future<void> _sync() async {
    if (!_ready || _disposed) return;
    final channels = _wanted();
    final want = channels.any((c) => c.notify) || _recording.isNotEmpty;
    if (!want) {
      if (_source != null) {
        _stop();
        notifyListeners();
      }
      return;
    }
    final source = _source;
    if (source != null) {
      if (!listEquals(channels, _channels)) {
        _channels = channels;
        source.update(channels);
      }
      return;
    }
    // UI-076: the answer may take minutes, with the app in use meanwhile.
    if (_asking) return;
    final next = sourceFor();
    if (next == null) return;
    final signIn = _signIn;
    final account = twitch.account?.userId;
    _asking = true;
    try {
      _permitted = await _out.prepare(InAppNoticeKind.live);
    } finally {
      _asking = false;
    }
    final now = _wanted();
    if (_disposed ||
        !(now.any((c) => c.notify) || _recording.isNotEmpty) ||
        twitch.account?.userId != account ||
        signIn != _signIn) {
      next.stop();

      // Another account, or nothing to watch: from the beginning.
      return _sync();
    }
    _source = next;
    _channels = now;
    _sub = next.start(now, _power).listen(_onEvent);
    notifyListeners();
  }

  void _onEvent(LiveEvent e) {
    if (e.status case final s?) {
      _status = s;
      notifyListeners();
    }
    final alert = e.alert;
    // Running only for recordings, or a kid profile: no notifications.
    if (alert == null || !_alerts) return;
    // The bell may have been turned off since the core last heard.
    final watched = _channels.where((c) => c.userId == alert.userId);
    if (watched.isNotEmpty && !watched.first.notify) return;
    if (_shown.any(
      (a) => a.streamId == alert.streamId && a.userId == alert.userId,
    )) {
      return;
    }
    _shown.add(alert);
    // TWI-050: broadcasts close together share one notification.
    final now = clock();
    final start = _batchStart;
    if (start == null || now.difference(start) > groupWindow) {
      _batch = [alert];
      _batchStart = now;
    } else {
      _batch = [..._batch, alert];
    }
    unawaited(_present(_batch, now));
    notifyListeners();
  }

  Future<void> _present(List<LiveAlertInfo> batch, DateTime now) {
    // A platform that shows the whole notice gets [SystemNotice.live];
    // others the single broadcast's texts or the group's title.
    final live = liveNoticeOf(l10n(), batch, now: now, quietHours: _quietHours);
    final t = batch.length == 1
        ? texts(batch.single)
        : (title: live.title, body: live.body);
    return _out.show(
      SystemNotice(
        kind: InAppNoticeKind.live,
        target: batch.first,
        title: t.title,
        body: t.body,
        live: live,
      ),
    );
  }

  void _stop() {
    _sub?.cancel();
    _sub = null;
    _source?.stop();
    _source = null;
    _status = null;
  }

  @override
  void dispose() {
    _disposed = true;
    twitch.removeListener(_listener);
    _stop();
    super.dispose();
  }
}
