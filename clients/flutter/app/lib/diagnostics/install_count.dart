// SPDX-License-Identifier: MPL-2.0
//
// SUB-030 (ADR-0228 §3, §5; owner decision 2026-12-09): the anonymous count
// of installs. Once a UTC day the app tells our backend that it is there:
// platform, version, «app» and a random id made for that day only, so two
// days cannot be linked and nothing says whose they are. On by default; the
// user is told on Home before anything is sent and can turn it off there or
// in Settings → Privacy. A build without a backend address
// (`KINOLUNE_ACCOUNT_URL`, every build until the launch of Kinolune+) has
// no counter at all.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import '../platform/form_factor.dart';
import '../services/preferences.dart';

/// Sends one count; true when the backend took it.
typedef InstallCountPost = Future<bool> Function(Map<String, Object> body);

class InstallCount extends ChangeNotifier {
  InstallCount({
    required this.preferences,
    required this.platform,
    required String version,
    required this.post,
    this.clock = DateTime.now,
  }) : version = releaseVersion(version);

  /// The counter of this build, or null: no backend address in it.
  static InstallCount? open({
    required String backendUrl,
    required Preferences preferences,
    required FormFactor formFactor,
    required String version,
    required bool tablet,
  }) {
    final url = pingUrl(backendUrl);
    final platform = platformName(
      Platform.operatingSystem,
      tv: formFactor == FormFactor.tv,
      tablet: tablet,
    );
    if (url == null || platform == null) return null;
    return InstallCount(
      preferences: preferences,
      platform: platform,
      version: version,
      post: (body) => _post(url, body),
    );
  }

  final Preferences preferences;
  final String platform;
  final String version;
  final InstallCountPost post;
  final DateTime Function() clock;

  bool _on = true;
  bool _answered = true;

  /// Sending is allowed in this run: the notice was answered, or an earlier
  /// run showed it and the user left it as it is.
  bool _allowed = false;
  bool _busy = false;
  bool _disposed = false;
  Timer? _timer;
  AppLifecycleListener? _resumed;

  /// The switch in Settings → Privacy.
  bool get on => _on;

  /// The Home card is to be shown.
  bool get noticeDue => _on && !_answered;

  /// Reads the choice and counts now, then looks once an hour and when the
  /// app comes back: a new day may have begun.
  Future<void> start() async {
    _on = await preferences.read(Preferences.installCount) != 'false';
    final notice = await preferences.read(Preferences.installCountNotice);
    _answered = notice == 'answered';
    _allowed = notice != null;
    if (_disposed) return;
    notifyListeners();
    _timer = Timer.periodic(
      const Duration(hours: 1),
      (_) => unawaited(count()),
    );
    _resumed = AppLifecycleListener(onResume: () => unawaited(count()));
    await count();
  }

  /// The card was on the screen. The first day is sent after an answer or
  /// from the next start on: there is time to say no.
  Future<void> noticeShown() async {
    if (await preferences.read(Preferences.installCountNotice) == null) {
      await preferences.write(Preferences.installCountNotice, 'shown');
    }
  }

  /// «Понятно».
  Future<void> acknowledge() async {
    await _answer();
    await count();
  }

  /// The switch, and «Выключить» on the card.
  Future<void> setOn(bool value) async {
    _on = value;
    await preferences.write(Preferences.installCount, value ? null : 'false');
    // Forget the day's id with the choice.
    if (!value) await preferences.write(Preferences.installCountDay, null);
    await _answer();
    if (value) await count();
  }

  Future<void> _answer() async {
    _answered = true;
    _allowed = true;
    if (!_disposed) notifyListeners();
    await preferences.write(Preferences.installCountNotice, 'answered');
  }

  /// Sends today's count unless it was sent.
  @visibleForTesting
  Future<void> count() async {
    if (!_on || !_allowed || _busy || _disposed) return;
    _busy = true;
    try {
      final today = clock().toUtc().toIso8601String().substring(0, 10);
      // `<day>` once sent; `<day> <id>` while the answer did not come: the
      // same id again is not counted twice.
      final saved = (await preferences.read(Preferences.installCountDay))
          ?.split(' ');
      final sameDay = saved?.first == today;
      if (sameDay && saved!.length == 1) return;
      final id = sameDay ? saved![1] : _newId();
      await preferences.write(Preferences.installCountDay, '$today $id');
      final known = await preferences.read(Preferences.installCountKnown);
      final sent = await post({
        'id': id,
        'kind': 'app',
        'platform': platform,
        'version': version,
        if (known == null) 'first': true,
      });
      // Turned off meanwhile: nothing of the day is kept.
      if (!sent || !_on) return;
      await preferences.write(Preferences.installCountDay, today);
      await preferences.write(Preferences.installCountKnown, 'true');
    } on Exception {
      // No network: the next hour tries again.
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _resumed?.dispose();
    super.dispose();
  }

  static String _newId() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  /// `1.2.0-alpha.3+50` → `1.2.0-alpha.3`: the build number stays here.
  @visibleForTesting
  static String releaseVersion(String version) => version.split('+').first;

  /// The backend's name of the platform; null for one it does not count.
  @visibleForTesting
  static String? platformName(
    String os, {
    bool tv = false,
    bool tablet = false,
  }) => switch (os) {
    'android' => tv ? 'android_tv' : 'android',
    'ios' => tablet ? 'ipados' : 'ios',
    'macos' || 'windows' || 'linux' => os,
    _ => null,
  };

  /// HTTPS, or plain HTTP on loopback for a local test backend.
  @visibleForTesting
  static Uri? pingUrl(String backend) {
    final base = Uri.tryParse(backend.trim());
    if (base == null || base.host.isEmpty) return null;
    final local = const {'localhost', '127.0.0.1', '::1'}.contains(base.host);
    if (base.scheme != 'https' && !(base.scheme == 'http' && local)) {
      return null;
    }
    return base.replace(
      pathSegments: [
        ...base.pathSegments.where((s) => s.isNotEmpty),
        'v1',
        'stats',
        'ping',
      ],
    );
  }

  static Future<bool> _post(Uri url, Map<String, Object> body) async {
    const timeout = Duration(seconds: 15);
    // No cookies, no version or system in the User-Agent: the body is all.
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..userAgent = 'Kinolune'; // l10n-ignore
    try {
      final request = await client.postUrl(url).timeout(timeout);
      request
        ..followRedirects = false
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body));
      final response = await request.close().timeout(timeout);
      await response.drain<void>().timeout(timeout);
      return response.statusCode == HttpStatus.noContent;
    } finally {
      client.close(force: true);
    }
  }
}
