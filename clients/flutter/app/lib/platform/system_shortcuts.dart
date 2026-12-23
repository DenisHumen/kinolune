// SPDX-License-Identifier: MPL-2.0
//
// Ways into the app from its icon (UI-078), on the channel
// `app.kinolune/shortcuts`: the menu of the Dock icon on a Mac
// (macos/Runner/DockMenu.swift) and the quick actions of the icon on an
// iPhone and iPad (ios/Runner/QuickActions.swift). `set` sends the items,
// each opens a `kinolune://` link; `togglePlay` comes back from the Dock.
//
// The titles are those of [ContinueWidget] and come from it: with App Lock,
// or a profile with a PIN there are none. Search and Downloads always stay.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../integration/player.dart' show SystemMediaSession;
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import 'app_links.dart';
import 'continue_widget.dart' show ContinueCard;

/// Keeps the items of the app's icon. One per [AppServices], held by
/// [ContinueWidget].
class SystemShortcuts {
  SystemShortcuts(
    this.services, {
    this.channel = const MethodChannel('app.kinolune/shortcuts'),
    SystemMediaSession? session,
    bool? dock,
    bool? supported,
  }) : _session = session ?? SystemMediaSession.instance,
       dock = dock ?? (!kIsWeb && Platform.isMacOS),
       supported =
           supported ?? (!kIsWeb && (Platform.isMacOS || Platform.isIOS));

  /// Titles in the menu of the Dock; the icon of an iPhone has the last one.
  static const dockTitles = 3;

  final AppServices services;
  final MethodChannel channel;
  final SystemMediaSession _session;

  /// The Dock of a Mac, not the icon of an iPhone.
  final bool dock;
  final bool supported;

  List<ContinueCard> _cards = const [];
  bool _on = false;
  String? _sent;

  /// Sends the items without titles: iOS still shows those of the last run.
  /// False where the system has no such menu.
  Future<bool> start() async {
    if (!supported) return false;
    _on = true;
    if (!await _send()) _on = false;
    if (!_on) return false;
    channel.setMethodCallHandler(_onCall);
    services.locale.addListener(_update);
    return true;
  }

  /// The titles that may be seen outside the app now, the last one first.
  void show(List<ContinueCard> cards) {
    if (!_on) return;
    _cards = cards.take(dock ? dockTitles : 1).toList();
    _update();
  }

  /// Takes the titles away.
  void dispose() {
    if (!_on) return;
    show(const []);
    _on = false;
    services.locale.removeListener(_update);
    channel.setMethodCallHandler(null);
  }

  void _update() => unawaited(_send());

  Future<bool> _send() async {
    final l = lookupAppLocalizations(
      services.locale.value ?? services.systemLocale(),
    );
    final args = {
      'items': [
        for (final c in _cards)
          {
            'kind': 'title',
            'title': c.title,
            'subtitle': c.season == null || c.episode == null
                ? null
                : l.showEpisodeCode(c.season!, c.episode!),
            'link': AppLink.play(c.id),
          },
        {
          'kind': 'search',
          'title': l.menuSearch,
          'link': '$kLinkScheme://search',
        },
        if (!dock)
          {
            'kind': 'downloads',
            'title': l.offlineScreenTitle,
            'link': '$kLinkScheme://downloads',
          },
      ],
      if (dock) ...{'play': l.castPlay, 'pause': l.castPause},
    };
    final text = '$args';
    if (text == _sent) return true;
    _sent = text;
    try {
      await channel.invokeMethod<void>('set', args);
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      debugPrint('Shortcuts: $e');
      _sent = null;
      return false;
    }
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'togglePlay') throw MissingPluginException();
    _session.togglePlay();
    return null;
  }
}
