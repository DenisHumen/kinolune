// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: the window of an unlocked achievement, also while a video plays:
// a small panel of the player bar's material (DSN-047) with the picture, the
// name and the text, like the one of Steam (owner 2026-12-17). It rises in
// the bottom right corner; over a video and on phones it comes from the top,
// away from subtitles and controls. It takes neither focus nor touches,
// never pauses, goes away by itself; several come one after another.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../integration/player.dart' show PlayerBarSurface, PlayerScreen;
import '../notices/notice_host.dart' show lookupL10n;
import '../platform/form_factor.dart';
import '../theme/kinolune_theme.dart';
import 'achievement_icon.dart';
import 'achievements_controller.dart';

class AchievementWindowHost extends StatefulWidget {
  const AchievementWindowHost({
    super.key,
    required this.controller,
    required this.child,
    this.held,
  });

  final AchievementsController controller;

  /// While true the window waits: nothing may cover somebody else's player
  /// (the Twitch embed).
  final ValueListenable<bool>? held;
  final Widget child;

  static const stay = Duration(seconds: 6);

  @override
  State<AchievementWindowHost> createState() => _AchievementWindowHostState();
}

class _AchievementWindowHostState extends State<AchievementWindowHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
    reverseDuration: const Duration(milliseconds: 260),
  );
  Achievement? _now;

  /// Where the current one came from; it does not jump when a video opens.
  bool _top = true;
  Timer? _leave;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChange);
    widget.held?.addListener(_onChange);
  }

  @override
  void didUpdateWidget(AchievementWindowHost old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller || old.held != widget.held) {
      old.controller.removeListener(_onChange);
      old.held?.removeListener(_onChange);
      widget.controller.addListener(_onChange);
      widget.held?.addListener(_onChange);
      _close();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChange);
    widget.held?.removeListener(_onChange);
    _leave?.cancel();
    _motion.dispose();
    super.dispose();
  }

  void _close() {
    _leave?.cancel();
    _leave = null;
    _motion.value = 0;
    _now = null;
  }

  void _onChange() {
    if (!mounted) return;
    final next = widget.controller.current;
    final now = _now;
    // The queue was cleared (another profile, the window turned off).
    if (now != null && next == null) return setState(_close);
    if (now != null || next == null || (widget.held?.value ?? false)) return;
    setState(() {
      _now = next;
      _top = PlayerScreen.anyOpen.value;
    });
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    reduce ? _motion.value = 1 : unawaited(_motion.forward(from: 0));
    widget.controller.playSound();
    _announce(next);
    _leave = Timer(AchievementWindowHost.stay, () => unawaited(_done(next)));
  }

  Future<void> _done(Achievement a) async {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!reduce) await _motion.reverse().orCancel.catchError((Object _) {});
    if (!mounted || !identical(_now, a)) return;
    setState(_close);
    widget.controller.shown(a);
    _onChange();
  }

  void _announce(Achievement a) {
    // Android reads the live region.
    if (defaultTargetPlatform == TargetPlatform.android) return;
    final l = lookupL10n(context);
    if (l == null) return;
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        '${l.achievementUnlocked}. ${a.title}. ${a.text}',
        Directionality.maybeOf(context) ?? TextDirection.ltr,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final a = _now;
    final size = MediaQuery.sizeOf(context);
    final ff = FormFactorScope.of(context);
    final tv = ff == FormFactor.tv;
    final compact = !tv && size.width < 600;
    final top = compact || _top;
    return Stack(
      children: [
        widget.child,
        if (a != null)
          Positioned(
            top: top ? (tv ? 40 : 16) : null,
            bottom: top ? null : (tv ? 40 : 20),
            left: compact ? 12 : null,
            right: compact ? 12 : (tv ? 56 : 20),
            child: SafeArea(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _motion,
                  builder: (context, _) {
                    final t = Curves.easeOutCubic.transform(_motion.value);
                    return Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, (top ? -1 : 1) * 56 * (1 - t)),
                        child: _Panel(
                          achievement: a,
                          width: compact ? null : (tv ? 520 : 400),
                          tv: tv,
                          glow: _motion.value,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({
    required this.achievement,
    required this.width,
    required this.tv,
    required this.glow,
  });

  final Achievement achievement;
  final double? width;
  final bool tv;
  final double glow;

  @override
  Widget build(BuildContext context) {
    final l = lookupL10n(context);
    if (l == null) return const SizedBox.shrink();
    final a = achievement;
    final text = Theme.of(context).textTheme;
    return Semantics(
      key: const ValueKey('achievement-window'),
      liveRegion: true,
      container: true,
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox(
          width: width,
          child: Stack(
            children: [
              Positioned.fill(child: PlayerBarSurface(radius: tv ? 22 : 16)),
              Padding(
                padding: EdgeInsets.all(tv ? 20 : 14),
                child: Row(
                  children: [
                    AchievementIcon(
                      achievement: a,
                      size: tv ? 80 : 60,
                      glow: glow,
                      fresh: true,
                    ),
                    SizedBox(width: tv ? 20 : 14),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            achievementGlows(a.level)
                                ? '${l.achievementUnlocked} · '
                                      '${achievementLevelName(l, a.level)}'
                                : l.achievementUnlocked,
                            style: (tv ? text.bodyMedium : text.bodySmall)
                                ?.copyWith(
                                  color: KColors.textPrimary.withValues(
                                    alpha: .82,
                                  ),
                                ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            a.title,
                            style: (tv ? text.titleLarge : text.titleMedium)
                                ?.copyWith(fontWeight: FontWeight.w600),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            a.text,
                            style: (tv ? text.bodyLarge : text.bodyMedium)
                                ?.copyWith(color: KColors.textSecondary),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
