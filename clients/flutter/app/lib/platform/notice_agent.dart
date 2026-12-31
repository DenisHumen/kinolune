// SPDX-License-Identifier: MPL-2.0
//
// The background half of «Найден новый сервер» (SRV-023, ADR-0192): what
// tells the user about a new server while the app is closed.
// * Linux — the light agent: the app's own executable with
//   `--notice-agent --data-dir <dir>`, started at login by an XDG
//   Autostart entry; the runner hands it to the Rust core before Flutter
//   starts (no engine, no window). It reads the switch from
//   `preferences.json` and quits once it is off.
// * Android — a periodic WorkManager check of the LAN (NSD, Wi-Fi only,
//   ServerNoticeWorker in Kotlin), switched over `app.kinolune/device`.
// * Elsewhere nothing yet: Windows and macOS need a notification identity
//   the app does not have yet (as for TWI-009); iOS has no background LAN
//   access at all (push, Kinolune+, later).

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../config.dart';
import '../services/preferences.dart';
import '../sources/server_notice.dart';
import 'app_image.dart';
import 'form_factor.dart';

/// File name of the XDG Autostart entry.
const kNoticeAgentAutostart = 'app.kinolune.notice-agent.desktop';

/// The switch that makes the app executable the agent (pa-server-notice).
const kNoticeAgentSwitch = '--notice-agent';

/// Turns the background notice on or off on this platform.
abstract class NoticeBackground {
  /// False hides the switch in the settings.
  bool get supported;

  /// Makes the background notice run ([on]) or stop.
  Future<void> apply({required bool on});
}

/// No background notice on this platform.
class NoNoticeBackground implements NoticeBackground {
  const NoNoticeBackground();

  @override
  bool get supported => false;

  @override
  Future<void> apply({required bool on}) async {}
}

/// Starts a detached process (the agent).
typedef ProcessStarter = Future<void> Function(
  String executable,
  List<String> arguments,
);

Future<void> _startDetached(String exe, List<String> args) async {
  await Process.start(exe, args, mode: ProcessStartMode.detached);
}

/// The desktop agent on Linux: an XDG Autostart entry plus a start now.
class LinuxNoticeAgent implements NoticeBackground {
  LinuxNoticeAgent({
    required this.executable,
    required this.dataDir,
    required this.autostartDir,
    this.start = _startDetached,
  });

  /// For this app: `$XDG_CONFIG_HOME/autostart` (`~/.config/autostart`),
  /// the AppImage itself when run from one. Null inside Flatpak (its
  /// autostart goes through the Background portal; not done yet) or
  /// without a home.
  static LinuxNoticeAgent? forThisApp(String dataDir) {
    final env = Platform.environment;
    if (env.containsKey('FLATPAK_ID')) return null;
    final config =
        env['XDG_CONFIG_HOME'] ??
        (env['HOME'] == null ? null : '${env['HOME']}/.config');
    if (config == null) return null;
    return LinuxNoticeAgent(
      executable: ownAppImage() ?? Platform.resolvedExecutable,
      dataDir: dataDir,
      autostartDir: '$config/autostart',
    );
  }

  final String executable;
  final String dataDir;
  final String autostartDir;
  final ProcessStarter start;

  File get autostartFile => File('$autostartDir/$kNoticeAgentAutostart');

  List<String> get arguments => [kNoticeAgentSwitch, '--data-dir', dataDir];

  /// The autostart entry (Desktop Entry Specification 1.5).
  String get desktopEntry {
    final exec = [executable, ...arguments].map(_quoteExec).join(' ');
    return '[Desktop Entry]\n'
        'Type=Application\n'
        'Name=Kinolune\n'
        'Comment=Tells about new Kinolune servers on the network\n'
        'Comment[ru]=Сообщает о новых серверах Kinolune в сети\n'
        'Comment[uk]=Повідомляє про нові сервери Kinolune у мережі\n'
        'Icon=app.kinolune\n'
        'Exec=$exec\n'
        'Terminal=false\n'
        'NoDisplay=true\n'
        'X-GNOME-Autostart-enabled=true\n';
  }

  @override
  bool get supported => true;

  @override
  Future<void> apply({required bool on}) async {
    try {
      if (!on) {
        // The running agent reads the switch and quits within a minute.
        if (await autostartFile.exists()) await autostartFile.delete();
        return;
      }
      await autostartFile.parent.create(recursive: true);
      await autostartFile.writeAsString(desktopEntry);
      // Now too, not only from the next login; a second agent finds the
      // lock taken and quits.
      await start(executable, arguments);
    } catch (e) {
      debugPrint('Notice agent: $e');
    }
  }
}

/// Quotes one Exec argument: reserved characters in double quotes, with
/// `"`, `` ` ``, `$` and `\` escaped; `%` doubled (field codes).
String _quoteExec(String arg) {
  final plain = RegExp(r'^[A-Za-z0-9_./=:+,@-]+$');
  final s = arg.replaceAll('%', '%%');
  if (plain.hasMatch(s)) return s;
  final escaped = s.replaceAllMapped(RegExp(r'["`$\\]'), (m) => '\\${m[0]}');
  // The value is itself an escaped string of the key file: double the
  // backslashes once more.
  return '"${escaped.replaceAll(r'\', r'\\')}"';
}

/// The Android LAN check (ServerNoticeWorker).
class AndroidServerChecks implements NoticeBackground {
  AndroidServerChecks({required this.dataDir, MethodChannel? channel})
    : channel = channel ?? const MethodChannel('app.kinolune/device');

  /// Where `preferences.json` and `server-notices.json` are.
  final String dataDir;
  final MethodChannel channel;

  @override
  bool get supported => true;

  @override
  Future<void> apply({required bool on}) async {
    try {
      await channel.invokeMethod<void>('serverNotices', {
        'on': on,
        'dataDir': dataDir,
      });
    } on PlatformException catch (e) {
      debugPrint('Server notices not scheduled: $e');
    } on MissingPluginException {
      // Older engine: nothing to schedule.
    }
  }
}

/// Asks Android 13+ for notifications, once for the whole app (BUG-500): not
/// over the first page of the setup, where nobody knows yet what they would be
/// about, but when there is a library, or with the first download.
Future<void> askForNotificationsOnce(
  Preferences preferences,
  Future<void> Function() ask,
) async {
  const asked = Preferences.serverNoticePermissionAsked;
  if (await preferences.read(asked) != null) return;
  await preferences.write(asked, 'true');
  await ask();
}

/// Whether this app asks for notifications by itself: an Android phone or
/// tablet (Android TV does not show them).
Future<void> Function()? notificationRequestFor(FormFactor form) =>
    Platform.isAndroid && form != FormFactor.tv && AppConfig.askNotifications
    ? requestNotificationPermission
    : null;

/// Asks Android 13+ for notifications (flutter_local_notifications).
Future<void> requestNotificationPermission() async {
  try {
    await FlutterLocalNotificationsPlugin()
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
  } catch (e) {
    debugPrint('Notification permission: $e');
  }
}

/// The background notice of this platform for the app's data directory.
NoticeBackground noticeBackgroundFor(String dataDir) {
  if (kIsWeb) return const NoNoticeBackground();
  if (Platform.isLinux) {
    return LinuxNoticeAgent.forThisApp(dataDir) ?? const NoNoticeBackground();
  }
  if (Platform.isAndroid) return AndroidServerChecks(dataDir: dataDir);
  return const NoNoticeBackground();
}

/// «Сообщать о новых серверах в сети»: the switch, the shown servers and
/// the background notice.
class ServerNotices {
  ServerNotices({
    required this.seen,
    required this.preferences,
    this.background = const NoNoticeBackground(),
    this.askPermission,
  });

  final ServerNoticeSeen seen;
  final Preferences preferences;
  final NoticeBackground background;

  /// Asks the system for notifications once (Android 13+ phones).
  final Future<void> Function()? askPermission;

  /// Whether the settings show the switch.
  bool get backgroundSupported => background.supported;

  /// On unless the user turned it off.
  Future<bool> enabled() async =>
      await preferences.read(Preferences.serverNoticeAgent) != 'false';

  /// The switch: stored first (the agent reads it), then applied. When that
  /// fails, it stays as it was (BUG-416).
  Future<void> setEnabled(bool on) async {
    final was = await preferences.read(Preferences.serverNoticeAgent);
    await preferences.write(Preferences.serverNoticeAgent, on ? null : 'false');
    try {
      await background.apply(on: on);
    } on Object {
      await preferences.write(Preferences.serverNoticeAgent, was);
      rethrow;
    }
  }

  /// At app start: makes the background follow the switch (the autostart
  /// entry may be gone, the executable may have moved).
  Future<void> start() async {
    if (!background.supported) return;
    final on = await enabled();
    await background.apply(on: on);
    final ask = askPermission;
    // BUG-500: the first start is the setup; the next one asks.
    if (on &&
        ask != null &&
        await preferences.read(Preferences.onboardingDone) == 'true') {
      await askForNotificationsOnce(preferences, ask);
    }
  }
}
