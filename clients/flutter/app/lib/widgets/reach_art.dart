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
import '../sources/source_text.dart' show sourceSpokenName;
import '../theme/kinolune_theme.dart';
import 'availability_status.dart';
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

/// How far labels in the same corner stand aside for the sign.
double reachMarkRoom(BuildContext context) =>
    KDensity.of(context).isTv ? 44 : 32;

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

List<ManagedSource> _off(AppServices services) => [
  for (final m in services.managedSources)
    if (services.outOfReach.down.contains(m.id)) m,
];

/// Which of [off] has the file [path]; null when it cannot be told.
ManagedSource? _sourceOf(List<ManagedSource> off, String path) {
  ManagedSource? of;
  for (final m in off) {
    final root = m.address.endsWith('/') ? m.address : '${m.address}/';
    if (path.startsWith(root)) of = m;
  }
  return of ?? (off.length == 1 ? off.single : null);
}

/// The source with the file [path], when it answers but does not let us in
/// (BUG-517): the password was changed there. Turning it on helps nobody.
TargetAvailability? refusedSourceOf(AppServices services, String path) =>
    _refused(services, _sourceOf(_off(services), path));

TargetAvailability? _refused(AppServices services, ManagedSource? source) {
  if (source == null) return null;
  final t = services.availability.ofSource(source.id);
  return t?.status == Availability.noAccess ? t : null;
}

String _name(AppLocalizations l, ManagedSource m) =>
    sourceSpokenName(l, m.name, m.type);

String? _refusedWhy(AppLocalizations l, TargetAvailability t) =>
    switch (availabilityReason(t)) {
      final reason? => availabilityReasonText(l, reason),
      null => null,
    };

/// Why the title does not play now, in one sentence or two.
String outOfReachText(AppServices services, AppLocalizations l, String path) {
  final off = _off(services);
  if (_noNetwork(services, off)) return l.outOfReachNoNetwork;
  final of = _sourceOf(off, path);
  if (_refused(services, of) case final t?) {
    return [
      '${l.availabilityLineNoAccess(targetName(l, t))}.',
      ?_refusedWhy(l, t),
    ].join(' ');
  }
  return of == null ? l.outOfReachSome : l.outOfReachServer(_name(l, of));
}

/// «Enter the password» of a source that refuses us.
class _FixButton extends StatelessWidget {
  const _FixButton(this.target);

  final TargetAvailability target;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: KButton(
        key: const ValueKey('out-of-reach-fix'),
        label: availabilityFixLabel(context.l10n, availabilityFix(target)),
        onPressed: () => runAvailabilityFix(context, target),
      ),
    ),
  );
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
    builder: (context, away) {
      final services = Services.read(context);
      final refused = away ? refusedSourceOf(services, path) : null;
      return PaAnimatedSize(
        duration: PaMotion.of(context).duration(KMotion.focus),
        alignment: Alignment.topCenter,
        child: !away
            ? const SizedBox(width: double.infinity)
            : Semantics(
                liveRegion: true,
                child: WorkNotice(
                  key: const ValueKey('out-of-reach-notice'),
                  icon: refused == null
                      ? Icons.power_settings_new_rounded
                      : Icons.lock_outline_rounded,
                  text: outOfReachText(services, context.l10n, path),
                  margin: const EdgeInsets.only(bottom: 14),
                  child: refused == null ? null : _FixButton(refused),
                ),
              ),
      );
    },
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
        final all = _off(services);
        final silent = [
          for (final m in all)
            if (_refused(services, m) == null) m,
        ];
        // What refuses us waits until the silent ones are back.
        final refused = silent.isEmpty && all.isNotEmpty
            ? _refused(services, all.first)
            : null;
        final off = silent.isEmpty ? all : silent;
        // Two of one name are counted, not named.
        final names = {for (final m in off) _name(l, m)};
        final shown = reach.value.isNotEmpty && off.isNotEmpty;
        // BUG-627: a phone in flight mode blames no server.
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
                    icon: refused != null
                        ? Icons.lock_outline_rounded
                        : noNetwork
                        ? Icons.wifi_off_rounded
                        : Icons.power_settings_new_rounded,
                    margin: margin,
                    text: refused != null
                        ? l.availabilityLineNoAccess(targetName(l, refused))
                        : noNetwork
                        ? l.availabilityLineNoNetwork
                        : off.length == 1
                        ? l.outOfReachTitle(names.single)
                        : off.length == 2 && names.length == 2
                        ? l.outOfReachSeveral(names.join(', '))
                        : l.outOfReachMany(off.length),
                    detail: refused != null
                        ? _refusedWhy(l, refused)
                        : switch ((noNetwork, here)) {
                            (true, true) => l.outOfReachNoNetworkHere,
                            (true, false) => l.outOfReachNoNetworkWait,
                            (false, true) => l.outOfReachPlaysHere,
                            (false, false) => l.outOfReachWait,
                          },
                    trailing: compact || refused != null ? null : button,
                    child: refused != null
                        ? _FixButton(refused)
                        : !compact || button == null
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
