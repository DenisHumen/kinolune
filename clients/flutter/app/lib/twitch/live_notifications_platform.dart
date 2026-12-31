// SPDX-License-Identifier: MPL-2.0
//
// Platform side of "X is live" (TWI-009): local notifications through
// flutter_local_notifications (BSD-3-Clause) and, on Android, a periodic
// WorkManager check (workmanager, MIT) for when the app process is gone.
//
// Android's limits, honestly: WorkManager runs periodic work at most every
// 15 minutes, and Doze, App Standby buckets and battery saver delay it
// further (hours for a rarely used app). Only a foreground service with a
// permanent notification would do better; we do not run one. So on Android
// a notification arrives within ~2 minutes while the app process lives
// (also in the background until Android stops it), and otherwise with the
// next WorkManager run.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_platform_secrets/pa_platform_secrets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import '../config.dart';
import '../integration/library.dart' show RustLibrary, coreDbFileName;
import '../l10n/l10n.dart';
import '../notices/in_app_notices.dart';
import '../notices/notifier.dart';
import '../services/notification_taps.dart';
import '../services/preferences.dart';
import 'core_twitch_backend.dart';
import 'live_notifications.dart';
import 'twitch_backend.dart' show TwitchUnavailable, TwitchUnavailableReason;
import 'twitch_models.dart';

/// Android notification channel of "X is live".
const kLiveChannelId = 'twitch_live';

/// Unique name of the WorkManager job.
const kLiveCheckTask = 'app.kinolune.twitch.live_check';

/// WorkManager period (Android's minimum).
const kLiveCheckPeriod = Duration(minutes: 15);

/// A background check announces broadcasts started at most this long ago:
/// the period plus what Doze usually adds.
const kLiveCheckMaxAge = Duration(minutes: 45);

/// Android channel of live notifications during the quiet hours (TWI-050):
/// low importance, no sound, no pop-up.
const kLiveQuietChannelId = 'twitch_live_quiet';

/// A stream frame bigger than this is not a preview: not shown.
const kLiveFrameMaxBytes = 3 << 20;

/// iOS categories of notifications (EXT-003): they carry the buttons, also
/// on the watch.
const kTitleTvCategory = 'title.tv';
const kTitleCategory = 'title';
const kLiveCategory = 'live';

/// Buttons of a notification about a title (ios/Runner/NoticeActions.swift).
const kNoticeActionTv = 'tv';
const kNoticeActionLater = 'later';

/// The categories of iOS. The buttons are plain: one that opens the app
/// would not be on the watch.
List<DarwinNotificationCategory> noticeCategories(AppLocalizations l) {
  final later = DarwinNotificationAction.plain(
    kNoticeActionLater,
    l.noticeActionLater,
  );
  return [
    DarwinNotificationCategory(
      kTitleTvCategory,
      actions: [
        DarwinNotificationAction.plain(kNoticeActionTv, l.noticeActionTv),
        later,
      ],
    ),
    DarwinNotificationCategory(kTitleCategory, actions: [later]),
    DarwinNotificationCategory(
      kLiveCategory,
      actions: [
        DarwinNotificationAction.plain(
          kLiveActionMute,
          l.twitchLiveNotificationMute,
        ),
      ],
    ),
  ];
}

/// Notification id of a broadcast: stable, 31-bit.
int liveNotificationId(String streamId) => liveNoticeId(streamId);

/// Downloads a notification's frame to a local file (the plugins take
/// paths): the frame URL in, the file or null out. Fake in tests.
typedef LiveFrameFetcher = Future<String?> Function(String url, int id);

/// [LiveFrameFetcher] over HTTPS into the app's temporary folder; one file
/// per notification id, overwritten by its next frame. Any failure: no
/// frame, the notification is shown without it.
Future<String?> fetchLiveFrame(String url, int id) async {
  final uri = Uri.tryParse(url);
  // Only Twitch's preview CDN (the URL is ours, from the login).
  if (uri == null || !isTwitchLivePreview(url)) return null;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
    final res = await req.close().timeout(const Duration(seconds: 8));
    final type = res.headers.contentType?.primaryType;
    if (res.statusCode != 200 || type != 'image') {
      await res.drain<void>();
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(const Duration(seconds: 8))) {
      bytes.add(chunk);
      if (bytes.length > kLiveFrameMaxBytes) return null;
    }
    final dir = Directory(
      '${(await getTemporaryDirectory()).path}/live-frames',
    );
    await dir.create(recursive: true);
    final file = File('${dir.path}/$id.jpg');
    await file.writeAsBytes(bytes.takeBytes(), flush: true);
    return file.path;
  } catch (e) {
    debugPrint('Live frame not fetched: $e');
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Notifications through flutter_local_notifications: Android, Linux
/// (freedesktop notifications over D-Bus), macOS and iOS. Windows needs an app
/// GUID registration that the app does not have yet: no notifications
/// there.
class PluginLiveNotifier implements RichLiveNotifier, TitleNotifier {
  PluginLiveNotifier({required this.l10n, this.fetchFrame = fetchLiveFrame});

  /// Strings in the current UI language (channel name, "Open").
  final AppLocalizations Function() l10n;

  /// The frame's download (TWI-050).
  final LiveFrameFetcher fetchFrame;

  static const _quietStart = DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  );

  final _plugin = FlutterLocalNotificationsPlugin();
  bool? _ready;
  Future<bool>? _settingUp;

  /// Buttons, taps and the tap that started the app; asks for nothing. iOS
  /// needs it at each start (EXT-003): until then a tap waits in the plugin.
  Future<bool> setUp() => _settingUp ??= _setUp();

  Future<bool> _setUp() async {
    if (kIsWeb || Platform.isWindows) return false;
    try {
      final ok = await _plugin.initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings(
            '@drawable/ic_stat_kinolune',
          ),
          linux: LinuxInitializationSettings(
            defaultActionName: l10n().twitchLiveNotificationOpen,
          ),
          // Asked with the first notification, not at the first launch
          // (BUG-155).
          macOS: _quietStart,
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
            notificationCategories: noticeCategories(l10n()),
          ),
        ),
        // QA-015: a tap opens the channel (the payload below).
        onDidReceiveNotificationResponse: _onTap,
      );
      // The app was started by a tap on one of ours.
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        final r = launch?.notificationResponse;
        NotificationTaps.instance.handleResponse(r?.payload, r?.actionId);
      }
      return ok ?? false;
    } catch (e) {
      debugPrint('Notifications not set up: $e');
      return false;
    }
  }

  @override
  Future<bool> init() async {
    final ready = _ready;
    // On iOS the user may have changed it in the system's settings.
    if (ready != null) return ready || await mayShow();
    if (kIsWeb || Platform.isWindows) return _ready = false;
    try {
      var permitted = await setUp();
      if (Platform.isAndroid) {
        final android = _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        permitted =
            await android?.requestNotificationsPermission() ?? permitted;
      }
      if (Platform.isIOS) {
        permitted =
            await _plugin
                .resolvePlatformSpecificImplementation<
                  IOSFlutterLocalNotificationsPlugin
                >()
                ?.requestPermissions(alert: true, badge: true, sound: true) ??
            permitted;
      }
      if (Platform.isMacOS) {
        permitted =
            await _plugin
                .resolvePlatformSpecificImplementation<
                  MacOSFlutterLocalNotificationsPlugin
                >()
                ?.requestPermissions(alert: true, badge: true, sound: true) ??
            permitted;
      }
      return _ready = permitted;
    } catch (e) {
      debugPrint('Live notifications unavailable: $e');
      return _ready = false;
    }
  }

  @override
  Future<bool> mayShow() async {
    if (kIsWeb || !Platform.isIOS || !await setUp()) return false;
    try {
      final now = await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.checkPermissions();
      return now?.isEnabled ?? false;
    } catch (e) {
      debugPrint('Notification permission not read: $e');
      return false;
    }
  }

  /// EXT-003. The text of an error may hold a title: only its type is logged.
  @override
  Future<void> showTitle(TitleNotice notice) async {
    try {
      await _plugin.show(
        id: notice.id,
        title: notice.title,
        body: notice.body,
        notificationDetails: titleNotificationDetails(notice),
        payload: notice.payload,
      );
    } catch (e) {
      debugPrint('Title notification not shown: ${e.runtimeType}');
    }
  }

  @override
  Future<void> show(
    LiveAlertInfo alert, {
    required String title,
    String? body,
  }) async {
    if (!await init()) return;
    try {
      await _plugin.show(
        id: liveNotificationId(alert.streamId),
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            kLiveChannelId,
            l10n().twitchLiveNotificationChannel,
            importance: Importance.high,
            priority: Priority.high,
            category: AndroidNotificationCategory.recommendation,
            when: alert.startedAt.millisecondsSinceEpoch,
            showWhen: true,
          ),
          linux: const LinuxNotificationDetails(),
          macOS: const DarwinNotificationDetails(),
          // In front the app has its own banner.
          iOS: const DarwinNotificationDetails(
            presentAlert: false,
            presentBanner: false,
          ),
        ),
        payload: 'twitch/channel/${alert.login}',
      );
    } catch (e) {
      debugPrint('Live notification not shown: $e');
    }
  }

  /// TWI-050: the frame, title and category, "Watch" and "Mute channel",
  /// a group's lines, silent in the quiet hours.
  @override
  Future<void> showNotice(LiveNotice notice) async {
    if (!await init()) return;
    final l = l10n();
    final frameUrl = notice.frameUrl;
    final frame = frameUrl == null
        ? null
        : await fetchFrame(frameUrl, notice.id);
    final summary = [?notice.body, ?notice.category].join(' · ');
    try {
      await _plugin.show(
        id: notice.id,
        title: notice.title,
        body: summary.isEmpty ? null : summary,
        notificationDetails: liveNotificationDetails(notice, l, frame: frame),
        payload: notice.payload,
      );
    } catch (e) {
      debugPrint('Live notification not shown: $e');
    }
    // The frame file stays while the notification lives (the shade reads
    // it when expanded); the next frame of the same id overwrites it.
  }

  /// Whether a notice of the app itself may be shown. It comes while the app
  /// is behind others, so it never asks the system for the permission: the
  /// question would cover what the person comes back for (BUG-653).
  Future<bool> _allowed() async {
    if (Platform.isIOS) return mayShow();
    if (!Platform.isAndroid) return init();
    if (!await setUp()) return false;
    return await _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.areNotificationsEnabled() ??
        false;
  }

  /// A plain notice of the app itself (BUG-072 «Найдено ваше устройство»)
  /// on its own Android channel; the same plugin, so a tap goes through
  /// [NotificationTaps]. False when notifications are off or unavailable.
  Future<bool> showAppNotice({
    required int id,
    required String title,
    required String body,
    required String payload,
    required String channelId,
    required String channelName,
  }) async {
    if (!await _allowed()) return false;
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            channelName,
            category: AndroidNotificationCategory.recommendation,
          ),
          linux: const LinuxNotificationDetails(),
          macOS: const DarwinNotificationDetails(),
        ),
        payload: payload,
      );
      return true;
    } catch (e) {
      debugPrint('App notice not shown: $e');
      return false;
    }
  }
}

/// iOS shows a notice about a title; the other platforms never get one.
@visibleForTesting
NotificationDetails titleNotificationDetails(TitleNotice notice) =>
    NotificationDetails(
      iOS: DarwinNotificationDetails(
        presentAlert: false,
        presentBanner: false,
        presentSound: !notice.quiet,
        interruptionLevel: notice.quiet ? InterruptionLevel.passive : null,
        categoryIdentifier: switch (notice.buttons) {
          TitleButtons.none => null,
          TitleButtons.later => kTitleCategory,
          TitleButtons.tvAndLater => kTitleTvCategory,
        },
      ),
    );

/// The platform details of [notice] with its downloaded [frame] (a path).
@visibleForTesting
NotificationDetails liveNotificationDetails(
  LiveNotice notice,
  AppLocalizations l, {
  String? frame,
}) {
  final first = notice.alerts.first;
  final single = !notice.grouped;
  final android = AndroidNotificationDetails(
    notice.quiet ? kLiveQuietChannelId : kLiveChannelId,
    notice.quiet
        ? l.twitchLiveNotificationQuietChannel
        : l.twitchLiveNotificationChannel,
    importance: notice.quiet ? Importance.low : Importance.high,
    priority: notice.quiet ? Priority.low : Priority.high,
    silent: notice.quiet,
    category: AndroidNotificationCategory.recommendation,
    when: first.startedAt.millisecondsSinceEpoch,
    showWhen: true,
    subText: single ? notice.category : null,
    styleInformation: !single
        ? InboxStyleInformation(notice.lines, contentTitle: notice.title)
        : frame != null
        ? BigPictureStyleInformation(
            FilePathAndroidBitmap(frame),
            contentTitle: notice.title,
            summaryText: notice.body,
          )
        : null,
    largeIcon: frame == null ? null : FilePathAndroidBitmap(frame),
    actions: [
      AndroidNotificationAction(
        kLiveActionWatch,
        l.noticeWatch,
        showsUserInterface: true,
      ),
      if (single)
        AndroidNotificationAction(
          kLiveActionMute,
          l.twitchLiveNotificationMute,
          showsUserInterface: true,
        ),
    ],
  );
  final linux = LinuxNotificationDetails(
    urgency: notice.quiet
        ? LinuxNotificationUrgency.low
        : LinuxNotificationUrgency.normal,
    suppressSound: notice.quiet,
    defaultActionName: l.noticeWatch,
    actions: [
      LinuxNotificationAction(key: kLiveActionWatch, label: l.noticeWatch),
      if (single)
        LinuxNotificationAction(
          key: kLiveActionMute,
          label: l.twitchLiveNotificationMute,
        ),
    ],
    // The frame as the notification's image (GNOME and KDE show it).
    icon: frame == null ? null : FilePathLinuxIcon(frame),
  );
  final darwin = DarwinNotificationDetails(
    presentSound: !notice.quiet,
    attachments: [if (frame != null) DarwinNotificationAttachment(frame)],
  );
  // The buttons of the watch (EXT-003). In front the app has its own banner.
  final ios = DarwinNotificationDetails(
    presentAlert: false,
    presentBanner: false,
    presentSound: !notice.quiet,
    interruptionLevel: notice.quiet ? InterruptionLevel.passive : null,
    categoryIdentifier: single ? kLiveCategory : null,
    threadIdentifier: kLiveCategory,
    attachments: [if (frame != null) DarwinNotificationAttachment(frame)],
  );
  return NotificationDetails(
    android: android,
    linux: linux,
    macOS: darwin,
    iOS: ios,
  );
}

/// A tap on any of the app's notifications (the plugin keeps one callback),
/// with the button pressed.
void _onTap(NotificationResponse r) =>
    NotificationTaps.instance.handleResponse(r.payload, r.actionId);

/// Turns the Android background check on or off (no-op elsewhere).
Future<void> scheduleBackgroundLiveChecks({required bool on}) async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    final wm = Workmanager();
    await wm.initialize(liveCheckDispatcher);
    if (!on) {
      await wm.cancelByUniqueName(kLiveCheckTask);
      return;
    }
    await wm.registerPeriodicTask(
      kLiveCheckTask,
      kLiveCheckTask,
      frequency: kLiveCheckPeriod,
      constraints: Constraints(
        networkType: NetworkType.connected,
        requiresBatteryNotLow: true,
      ),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  } catch (e) {
    debugPrint('Background live checks not scheduled: $e');
  }
}

/// WorkManager's entry point in a background isolate.
@pragma('vm:entry-point')
void liveCheckDispatcher() {
  Workmanager().executeTask((task, input) => runBackgroundLiveCheck());
}

/// One background check: favourites with a bell, one `GET /streams`
/// through the core, notifications for new broadcasts. Returns true when
/// done (also when there is nothing to do), false to let WorkManager retry.
Future<bool> runBackgroundLiveCheck() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (AppConfig.twitchClientId.isEmpty) return true;
  try {
    final dir = await getApplicationSupportDirectory();
    final prefs = FilePreferences('${dir.path}/preferences.json');
    if (await prefs.read(Preferences.twitchLiveNotifications) == 'false') {
      return true;
    }
    final raw = await prefs.read(Preferences.twitchFavorites);
    final favorites = raw == null
        ? const <TwitchFavorite>[]
        : [
            for (final j in jsonDecode(raw) as List)
              ?TwitchFavorite.fromJson(j),
          ];
    final channels = [
      for (final f in favorites)
        if (f.userId case final id?)
          LiveWatch(
            userId: id,
            login: f.login,
            displayName: f.displayName ?? f.login,
            notify: f.notify,
          ),
    ];
    if (!channels.any((c) => c.notify)) return true;
    await RustLibrary.ensureInitialized();
    // The token is in the Keystore (CORE-015), as in the app.
    await openPlatformSecrets(dataDir: dir.path) ??
        await core.secretsOpenDefault(dataDir: dir.path);
    final backend = await CoreTwitchBackend.open(
      dbPath: '${dir.path}/$coreDbFileName',
      dataDir: dir.path,
      clientId: AppConfig.twitchClientId,
    );
    if (backend.account == null) return true;
    // BUG-108: no family hook here, so a refresh would leave the user's
    // other devices with a spent sign-in; the app refreshes and shares it.
    backend.holdSharedRefresh();
    final List<LiveAlertInfo> alerts;
    try {
      alerts = await backend.checkLiveOnce(channels, maxAge: kLiveCheckMaxAge);
    } on TwitchUnavailable catch (e) {
      if (e.reason == TwitchUnavailableReason.awaitingSync) {
        debugPrint('Background live check: waiting for the app to renew');
        return true;
      }
      rethrow;
    }
    final locale =
        parseLocaleTag(await prefs.read(Preferences.locale)) ??
        const Locale('en');
    final l10n = lookupAppLocalizations(locale);
    // SUB-005: through the Notifier, as in the app.
    final platform = PluginLiveNotifier(l10n: () => l10n);
    final notifier = LocalNotifier(
      banners: InAppNotices(),
      system: () => platform,
    );
    // TWI-050: one grouped notification for what this check found, only
    // channels with their bell on, silent in the quiet hours.
    final belled = {
      for (final c in channels)
        if (c.notify) c.userId,
    };
    final notices = liveNoticesOf(
      l10n,
      [
        for (final a in alerts)
          if (belled.contains(a.userId)) a,
      ],
      now: DateTime.now(),
      quietHours: LiveQuietHours.parse(await prefs.read(kLiveQuietHoursKey)),
    );
    for (final n in notices) {
      await notifier.show(
        SystemNotice(
          kind: InAppNoticeKind.live,
          target: n.alerts.first,
          title: n.title,
          body: n.body,
          live: n,
        ),
      );
    }
    return true;
  } catch (e) {
    debugPrint('Background live check failed: $e');
    return false;
  }
}
