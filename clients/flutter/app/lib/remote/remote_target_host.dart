// SPDX-License-Identifier: MPL-2.0
//
// Runs the controlled side of the remote (UI-050) above the navigator of a
// TV or a computer. On a phone it serves only the user's watch (EXT-002).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../platform/outside_start.dart';
import '../screens/playback.dart' show playVideo;
import '../services/app_services.dart';
import '../widgets/format.dart';
import '../integration/library.dart';
import '../integration/player.dart' show PlayerScreen;
import 'remote_island.dart';
import 'remote_protocol.dart';
import 'remote_target.dart';

class RemoteTargetHost extends StatefulWidget {
  const RemoteTargetHost({
    super.key,
    required this.services,
    required this.navigatorKey,
    required this.goHome,
    required this.enabled,
    required this.child,
  });

  final AppServices services;
  final GlobalKey<NavigatorState> navigatorKey;
  final VoidCallback goHome;

  /// Off on phones: they are the remote, and nobody but the watch of the
  /// user controls their player.
  final bool enabled;
  final Widget child;

  @override
  State<RemoteTargetHost> createState() => _RemoteTargetHostState();
}

class _RemoteTargetHostState extends State<RemoteTargetHost> {
  RemoteTarget? _target;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(RemoteTargetHost old) {
    super.didUpdateWidget(old);
    if (old.services == widget.services && old.enabled == widget.enabled) {
      return;
    }
    _stop(old.services);
    _start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // This host is under the localizations: the Mac's panel gets its words.
    widget.services.remoteIsland.labels = RemoteIsland.labelsOf(context.l10n);
  }

  void _start() {
    final s = widget.services;
    if (!widget.enabled && !s.watchRemote.supported) return;
    final target = _target = RemoteTarget(
      sync: s.sync,
      handoff: s.handoff,
      describe: (id) => _describe(s, id),
      navigator: widget.navigatorKey,
      goHome: () => widget.goHome(),
      allowed: widget.enabled ? s.remoteAllowed : _always,
      open: (id, {positionMs, required wanted}) =>
          _open(s, id, positionMs, wanted),
      gate: () => _gate(s),
      announce: widget.enabled,
    )..start();
    if (!widget.enabled) s.watchRemote.phone = target;
  }

  static final _always = ValueNotifier(true);

  void _stop(AppServices s) {
    s.watchRemote.phone = null;
    _target?.dispose();
    _target = null;
  }

  static const _window = MethodChannel('app.kinolune/window');

  /// The window of a Mac comes to the front by itself ([_front]).
  static bool get _comesForward =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// Nobody sees the app: a film would play into the dark.
  static bool get _hidden => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.paused ||
    AppLifecycleState.hidden ||
    AppLifecycleState.detached => true,
    AppLifecycleState.resumed || AppLifecycleState.inactive || null => false,
  };

  /// Why no title may open here now. The choice of a profile comes first:
  /// until it is made, the active one is only the last one.
  static RemoteNo? _gate(AppServices s) {
    if (!s.loaded || s.onboardingPending) return RemoteNo.notReady;
    if (s.profileControl.pickerPending) return RemoteNo.picker;
    if (_hidden && !_comesForward) return RemoteNo.background;
    if (s.profileControl.locked) return RemoteNo.locked;
    return null;
  }

  /// Plays [id] here: from [positionMs], where the other device is
  /// (EXT-002), or without it from its saved place (EXT-005); [playVideo]
  /// asks the family for a newer one. Nobody may be in front of this screen,
  /// so it asks nothing. What plays goes on until the title is known to open.
  Future<RemoteNo?> _open(
    AppServices s,
    String id,
    int? positionMs,
    bool Function() asked,
  ) async {
    // A link or an opened file may come meanwhile, too (BUG-272).
    final start = OutsideStart();
    bool wanted() => asked() && start.wanted;
    if (_gate(s) case final closed?) return closed;
    final item = await s.library.item(id);
    if (item == null) return RemoteNo.notFound;
    if (item.unplayable != null) return RemoteNo.unplayable;
    if (await _discTrouble(s.library, item) case final trouble?) return trouble;
    final from =
        positionMs ?? resumePositionMs(await s.library.progress(item.id));
    if (!wanted()) return RemoteNo.failed;
    if (_comesForward && !await _front()) return RemoteNo.background;
    if (_gate(s) case final closed?) return closed;
    if (!wanted()) return RemoteNo.failed;
    // A file from outside the library has a player and no session.
    bool plays() =>
        PlayerScreen.anyOpen.value || s.handoff.playingItemId != null;
    final played = plays();
    final root = widget.navigatorKey.currentContext;
    if (root == null || !root.mounted) return RemoteNo.failed;
    if (!await start.clear(root) || !mounted) return RemoteNo.failed;
    if (played) widget.goHome();
    // Two players must not play at once.
    if (plays()) return RemoteNo.failed;
    if (_gate(s) case final closed?) return closed;
    final context = widget.navigatorKey.currentContext;
    if (!wanted() || context == null || !context.mounted) {
      return RemoteNo.failed;
    }
    // Its future ends with the player: before the session began, that means
    // that there was no player at all.
    final begun = Completer<RemoteNo?>();
    void end(RemoteNo? no) {
      if (!begun.isCompleted) begun.complete(no);
    }

    void onSession() {
      if (s.handoff.playingItemId == item.id) end(null);
    }

    s.handoff.session.addListener(onSession);
    unawaited(
      playVideo(
        context,
        item,
        startPositionMs: from,
        askVersion: false,
        wanted: wanted,
        // A disc read anew may turn out protected only now.
        onUnplayable: (_) => end(RemoteNo.unplayable),
      ).then(
        (_) => end(RemoteNo.failed),
        onError: (Object e) {
          debugPrint('Remote: player not opened: ${e.runtimeType}');
          end(RemoteNo.failed);
        },
      ),
    );
    final no = await begun.future;
    s.handoff.session.removeListener(onSession);
    return no;
  }

  /// A disc is read before the old player closes: a protected one has a
  /// dialog, and nobody may be there to close it.
  static Future<RemoteNo?> _discTrouble(
    Library library,
    LibraryItem item,
  ) async {
    if (library is! LibraryDisc) return null;
    try {
      final disc = await (library as LibraryDisc)
          .discPlayback(item)
          .timeout(const Duration(seconds: 20));
      return disc?.protection == null ? null : RemoteNo.unplayable;
    } catch (e) {
      debugPrint('Remote: disc of ${item.id} not read: $e');
      return RemoteNo.sourceOff;
    }
  }

  /// Brings the window forward; false if nobody can see it a second later.
  static Future<bool> _front() async {
    try {
      await _window
          .invokeMethod<void>('front')
          .timeout(const Duration(seconds: 1));
    } on MissingPluginException {
      // A test or an older runner.
    } catch (e) {
      debugPrint('Remote: window not in front: $e');
    }
    for (var i = 0; i < 10 && _hidden; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return !_hidden;
  }

  Future<RemoteTitle?> _describe(AppServices s, String id) async {
    final item = await s.library.item(id);
    final context = widget.navigatorKey.currentContext;
    if (item == null || context == null || !context.mounted) return null;
    final code = item.kind == ItemKind.episode
        ? episodeCode(context.l10n, item)
        : null;
    final show = code == null || item.showId == null
        ? null
        : await s.library.item(item.showId!);
    return (
      title: show?.title ?? item.title,
      subtitle: code == null
          ? item.year?.toString()
          : show == null
          ? code
          : '$code  ${item.title}',
      poster: show?.posterUrl ?? item.posterUrl,
    );
  }

  @override
  void dispose() {
    _stop(widget.services);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
