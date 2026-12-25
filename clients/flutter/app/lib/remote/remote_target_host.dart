// SPDX-License-Identifier: MPL-2.0
//
// Runs the controlled side of the remote (UI-050) above the navigator of a
// TV or a computer. On a phone it serves only the user's watch (EXT-002).

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../screens/playback.dart' show playVideo;
import '../services/app_services.dart';
import '../widgets/format.dart';
import '../integration/library.dart';
import 'remote_island.dart';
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
      open: (id, positionMs) => _open(s, id, positionMs),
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

  /// EXT-002: plays [id] here from [positionMs], where the other device is
  /// ([playVideo] asks the family for a newer place). Nobody may be in front
  /// of this screen, so it asks nothing.
  Future<bool> _open(AppServices s, String id, int positionMs) async {
    bool covered() =>
        !s.loaded ||
        s.onboardingPending ||
        s.profileControl.locked ||
        s.profileControl.pickerPending;
    if (covered()) return false;
    final item = await s.library.item(id);
    if (item == null || item.unplayable != null) return false;
    if (s.handoff.playingItemId != null) {
      widget.goHome();
      // The closing player ends the session of the old title.
      for (var i = 0; i < 20 && s.handoff.playingItemId != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    final context = widget.navigatorKey.currentContext;
    if (context == null || !context.mounted || covered()) return false;
    unawaited(
      playVideo(context, item, startPositionMs: positionMs, askVersion: false),
    );
    return true;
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
