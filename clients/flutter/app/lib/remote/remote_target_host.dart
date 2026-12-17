// SPDX-License-Identifier: MPL-2.0
//
// Runs the controlled side of the remote (UI-050) above the navigator of a
// TV or a computer.

import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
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

  /// Off on phones: they are the remote.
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
    _target?.dispose();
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
    _target = widget.enabled
        ? (RemoteTarget(
            sync: s.sync,
            handoff: s.handoff,
            describe: (id) => _describe(s, id),
            navigator: widget.navigatorKey,
            goHome: () => widget.goHome(),
            allowed: s.remoteAllowed,
          )..start())
        : null;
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
    _target?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
