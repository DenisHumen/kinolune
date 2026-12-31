// SPDX-License-Identifier: MPL-2.0
//
// UI-085: a card whose only server or disk is off: grey artwork and a small
// sign in its corner, in words for a screen reader. The page of the title
// says which server it is ([ReachNotice]). The artwork is never mounted
// again when the colour goes or comes back.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAnimatedSize, PaMotion;

import '../l10n/l10n.dart';
import '../files/library_upload.dart' show openDownloadsScreen;
import '../library/out_of_reach.dart';
import '../offline/offline_downloads.dart' show OfflineState;
import '../services/app_services.dart';
import '../sources/availability.dart';
import '../sources/source_manager.dart' show ManagedSource;
import '../theme/kinolune_theme.dart';
import 'focusable.dart' show KButton;
import 'watched_dim.dart';
import 'work_page.dart' show WorkNotice;

/// The colour matrix of a card out of reach by [amount]: no colour at all,
/// a little darker.
List<double> outOfReachMatrix(double amount) {
  final t = amount.clamp(0.0, 1.0);
  final s = 1 - t;
  final b = 1 - .22 * t;
  const lr = .2126, lg = .7152, lb = .0722;
  return [
    b * (s + t * lr), b * t * lg, b * t * lb, 0, 0, //
    b * t * lr, b * (s + t * lg), b * t * lb, 0, 0, //
    b * t * lr, b * t * lg, b * (s + t * lb), 0, 0, //
    0, 0, 0, 1, 0,
  ];
}

OutOfReach? outOfReachOf(BuildContext context) =>
    context.getInheritedWidgetOfExactType<Services>()?.notifier?.outOfReach;

/// Whether the title [id] is out of reach, kept up to date. Without app
/// services (isolated widget tests) or without an [id] nothing is.
class ReachBuilder extends StatelessWidget {
  const ReachBuilder({super.key, required this.id, required this.builder});

  final String? id;
  final Widget Function(BuildContext context, bool away) builder;

  @override
  Widget build(BuildContext context) {
    final reach = outOfReachOf(context);
    final id = this.id;
    if (reach == null || id == null) return builder(context, false);
    return ValueListenableBuilder<Set<String>>(
      valueListenable: reach,
      builder: (context, ids, _) => builder(context, ids.contains(id)),
    );
  }
}

/// [child] without colour and with the sign while [away].
class ReachArt extends StatelessWidget {
  const ReachArt({super.key, required this.away, required this.child});

  final bool away;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        TweenAnimationBuilder<double>(
          tween: Tween(end: away ? 1 : 0),
          duration: PaMotion.of(context).duration(KMotion.focus),
          curve: Curves.easeOut,
          builder: (context, amount, child) => WatchedDimLayer(
            amount: amount,
            matrix: outOfReachMatrix,
            child: child!,
          ),
          child: child,
        ),
        if (away)
          Positioned(
            left: 8,
            top: 8,
            child: DecoratedBox(
              key: const ValueKey('out-of-reach-mark'),
              decoration: BoxDecoration(
                color: KColors.sunken.withValues(alpha: .78),
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: EdgeInsets.all(d.isTv ? 7 : 5),
                child: Icon(
                  Icons.power_settings_new_rounded,
                  size: d.isTv ? 22 : 16,
                  color: KColors.onArt,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// It is not the servers: this device itself has no network.
bool _noNetwork(AppServices services, List<ManagedSource> off) =>
    off.isNotEmpty &&
    off.every(
      (m) =>
          services.availability.ofSource(m.id)?.status ==
          Availability.noNetwork,
    );

/// Why the title does not play now, in one sentence.
String outOfReachText(AppServices services, AppLocalizations l, String path) {
  final reach = services.outOfReach;
  final off = [
    for (final m in services.managedSources)
      if (reach.down.contains(m.id)) m,
  ];
  if (_noNetwork(services, off)) return l.outOfReachNoNetwork;
  ManagedSource? of;
  for (final m in off) {
    final root = m.address.endsWith('/') ? m.address : '${m.address}/';
    if (path.startsWith(root)) of = m;
  }
  of ??= off.length == 1 ? off.single : null;
  return of == null ? l.outOfReachSome : l.outOfReachServer(of.name);
}

/// The notice on the page of a title that is out of reach; it goes away by
/// itself when the server answers again.
class ReachNotice extends StatelessWidget {
  const ReachNotice({super.key, required this.id, required this.path});

  final String id;

  /// The file of the title: which server it is.
  final String path;

  @override
  Widget build(BuildContext context) => ReachBuilder(
    id: id,
    builder: (context, away) => PaAnimatedSize(
      duration: PaMotion.of(context).duration(KMotion.focus),
      alignment: Alignment.topCenter,
      child: !away
          ? const SizedBox(width: double.infinity)
          : Semantics(
              liveRegion: true,
              child: WorkNotice(
                key: const ValueKey('out-of-reach-notice'),
                icon: Icons.power_settings_new_rounded,
                text: outOfReachText(
                  Services.read(context),
                  context.l10n,
                  path,
                ),
                margin: const EdgeInsets.only(bottom: 14),
              ),
            ),
    ),
  );
}

/// Over the films while a server or a disk with some of them is off: which
/// one, that they come back by themselves, and the way to what is on this
/// device. Goes away by itself. Not on a TV, where pages have no notices: the
/// cards and the pages of the films say it.
class ServerOffNotice extends StatelessWidget {
  const ServerOffNotice({super.key, this.margin = EdgeInsets.zero});

  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final reach = outOfReachOf(context);
    if (reach == null || KDensity.of(context).isTv) {
      return const SizedBox.shrink();
    }
    final l = context.l10n;
    return ListenableBuilder(
      listenable: reach,
      builder: (context, _) {
        final services = Services.read(context);
        final off = [
          for (final m in services.managedSources)
            if (reach.down.contains(m.id)) m,
        ];
        final shown = reach.value.isNotEmpty && off.isNotEmpty;
        // BUG-458: a phone in flight mode blames no server.
        final noNetwork = _noNetwork(services, off);
        final here =
            services.offline?.downloads.any(
              (d) => d.state == OfflineState.done,
            ) ??
            false;
        final button = !here
            ? null
            : KButton(
                key: const ValueKey('server-off-downloads'),
                label: l.outOfReachOpenDownloads,
                onPressed: () => openDownloadsScreen(context),
              );
        // A phone has no room for it beside the words.
        final compact = KDensity.of(context).isCompact(context);
        return PaAnimatedSize(
          duration: PaMotion.of(context).duration(KMotion.focus),
          alignment: Alignment.topCenter,
          child: !shown
              ? const SizedBox(width: double.infinity)
              : Semantics(
                  liveRegion: true,
                  child: WorkNotice(
                    key: const ValueKey('server-off-notice'),
                    icon: noNetwork
                        ? Icons.wifi_off_rounded
                        : Icons.power_settings_new_rounded,
                    margin: margin,
                    text: noNetwork
                        ? l.availabilityLineNoNetwork
                        : off.length == 1
                        ? l.outOfReachTitle(off.single.name)
                        : l.outOfReachSeveral(
                            off.map((m) => m.name).join(', '),
                          ),
                    detail: switch ((noNetwork, here)) {
                      (true, true) => l.outOfReachNoNetworkHere,
                      (true, false) => l.outOfReachNoNetworkWait,
                      (false, true) => l.outOfReachPlaysHere,
                      (false, false) => l.outOfReachWait,
                    },
                    trailing: compact ? null : button,
                    child: !compact || button == null
                        ? null
                        : Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: button,
                            ),
                          ),
                  ),
                ),
        );
      },
    );
  }
}
