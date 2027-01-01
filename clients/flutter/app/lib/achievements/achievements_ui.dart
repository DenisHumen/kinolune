// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: the page «Достижения» of the active profile, the strip on the
// page of a title and the row in Settings. Without Kinolune+ there are only
// blurred shapes: no title, text, sign or number gets into the tree.

import 'dart:ui' show ImageFilter;

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/achievement_colors.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/moon.dart';
import '../widgets/page_bar.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/work_page.dart' show WorkWaiting;
import 'achievement_icon.dart';
import 'achievements_controller.dart';

/// Reads a list again whenever the controller says something changed.
class _Reader extends StatefulWidget {
  const _Reader({super.key, required this.read, required this.builder});

  final Future<List<Achievement>> Function(AchievementsController c) read;
  final Widget Function(BuildContext, AchievementsView, List<Achievement>?)
  builder;

  @override
  State<_Reader> createState() => _ReaderState();
}

class _ReaderState extends State<_Reader> {
  AchievementsController? _c;
  List<Achievement>? _all;
  int _run = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = Services.of(context).achievements;
    if (identical(c, _c)) return;
    _c?.removeListener(_load);
    _c = c..addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _c?.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final run = ++_run;
    var all = const <Achievement>[];
    try {
      if (_c!.view != AchievementsView.none) all = await widget.read(_c!);
    } catch (e) {
      debugPrint('Achievements: $e');
    }
    if (mounted && run == _run) setState(() => _all = all);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _c!.view, _all);
}

/// «Достижения» in the profile section of Settings; nothing where there
/// are none to show.
class AchievementsSettingsTile extends StatelessWidget {
  const AchievementsSettingsTile({super.key});

  @override
  Widget build(BuildContext context) => _Reader(
    read: (c) => c.all(),
    builder: (context, view, all) {
      if (view == AchievementsView.none) return const SizedBox.shrink();
      final l = context.l10n;
      return SettingsTile(
        key: const ValueKey('settings-achievements'),
        icon: Icons.workspace_premium_outlined,
        title: l.achievementsTitle,
        subtitle: view == AchievementsView.full && all != null
            ? l.achievementsCount(
                all.where((a) => a.unlocked).length,
                all.length,
              )
            : null,
        trailing: view == AchievementsView.silhouettes
            ? const KinolunePlusBadge()
            : null,
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const AchievementsScreen()),
        ),
      );
    },
  );
}

/// [all] as the page shows it: unlocked (the newest first), waiting (the
/// closest first) and how many keep their secret.
@visibleForTesting
({List<Achievement> unlocked, List<Achievement> locked, int hidden})
sortAchievements(List<Achievement> all) {
  double part(Achievement a) => a.need == 0 ? 0 : a.have / a.need;
  final order = {for (final (i, a) in all.indexed) a.id: i};
  return (
    unlocked: [
      for (final a in all)
        if (a.unlocked) a,
    ]..sort((a, b) => b.unlockedAt!.compareTo(a.unlockedAt!)),
    locked:
        [
          for (final a in all)
            if (!a.unlocked && !a.hidden) a,
        ]..sort((a, b) {
          final by = part(b).compareTo(part(a));
          return by != 0 ? by : order[a.id]!.compareTo(order[b.id]!);
        }),
    hidden: all.where((a) => !a.unlocked && a.hidden).length,
  );
}

/// «Открыто 12 из 35 (34 %)» beside its ring: the moon of the collection.
class _Summary extends StatelessWidget {
  const _Summary({required this.all, this.large = false});

  final List<Achievement> all;

  /// At the head of the page.
  final bool large;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final done = all.where((a) => a.unlocked).length;
    final part = all.isEmpty ? 0.0 : done / all.length;
    final side = large ? 104.0 : 52.0;
    return Row(
      children: [
        ExcludeSemantics(
          child: SizedBox.square(
            dimension: side,
            child: PaMoonRing(
              progress: part,
              greet: large,
              inset: 3,
              scale: side / 44,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: KColors.lens,
                ),
                child: Center(
                  child: Text(
                    '$done',
                    textScaler: TextScaler.noScaling,
                    style: (large ? theme.headlineLarge : theme.titleLarge)
                        ?.copyWith(color: KColors.onArt),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: large ? 22 : 16),
        Expanded(
          child: Text(
            l.achievementsSummary(done, all.length, (part * 100).floor()),
            key: const ValueKey('achievements-count'),
            style: large ? theme.headlineSmall : theme.titleMedium,
          ),
        ),
      ],
    );
  }
}

/// All achievements of the profile, or only those of one title.
class AchievementsScreen extends StatelessWidget {
  const AchievementsScreen({super.key, this.itemId});

  final String? itemId;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      key: const ValueKey('achievements-screen'),
      appBar: kLargeTitleBar(context, l.achievementsTitle, centerTitle: true),
      body: _Reader(
        read: (c) => itemId == null ? c.all() : c.of(itemId!),
        builder: (context, view, all) => switch (view) {
          _ when all == null && view != AchievementsView.none => const Align(
            alignment: Alignment.topCenter,
            child: SizedBox(width: 760, child: WorkWaiting(rows: 7)),
          ),
          _ when all == null => const SizedBox.shrink(),
          AchievementsView.none => const SizedBox.shrink(),
          AchievementsView.silhouettes => const _Invitation(),
          AchievementsView.full => _Page(all: all, settings: itemId == null),
        },
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.all, required this.settings});

  final List<Achievement> all;
  final bool settings;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final c = Services.of(context).achievements;
    final text = Theme.of(context).textTheme;
    final s = sortAchievements(all);
    Widget heading(String title) => Padding(
      padding: const EdgeInsets.only(top: 28, bottom: 10),
      child: Text(title, style: text.titleLarge),
    );
    // Two in a line where there is width for it: the page is a collection,
    // not a table.
    final two =
        !d.isTv &&
        MediaQuery.sizeOf(context).width >= 1000 &&
        MediaQuery.textScalerOf(context).scale(16) < 22;
    List<Widget> pairs(List<Widget> rows) => !two
        ? rows
        : [
            for (var i = 0; i < rows.length; i += 2)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: rows[i]),
                  const SizedBox(width: 32),
                  Expanded(
                    child: i + 1 < rows.length
                        ? rows[i + 1]
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
          ];
    final rows = <Widget>[
      _Summary(all: all, large: true),
      if (s.unlocked.isNotEmpty) heading(l.achievementsUnlocked),
      ...pairs([
        for (final (i, a) in s.unlocked.indexed)
          AchievementRow(
            key: ValueKey('achievement-${a.id}'),
            achievement: a,
            autofocus: d.isTv && i == 0,
          ),
      ]),
      if (s.locked.isNotEmpty || s.hidden > 0) heading(l.achievementsAhead),
      ...pairs([
        for (final (i, a) in s.locked.indexed)
          AchievementRow(
            key: ValueKey('achievement-${a.id}'),
            achievement: a,
            autofocus: d.isTv && i == 0 && s.unlocked.isEmpty,
          ),
        if (s.hidden > 0) _HiddenRow(count: s.hidden),
      ]),
      if (settings)
        Padding(
          padding: const EdgeInsets.only(top: 28),
          child: SettingsSection(
            title: l.achievementsWindowTitle,
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: c.windowEnabled,
                builder: (context, on, _) => SettingsSwitchTile(
                  key: const ValueKey('achievements-window'),
                  icon: Icons.picture_in_picture_alt_outlined,
                  title: l.achievementsWindowSwitch,
                  subtitle: l.achievementsWindowSwitchSubtitle,
                  value: on,
                  onChanged: c.setWindowEnabled,
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: c.soundEnabled,
                builder: (context, on, _) => SettingsSwitchTile(
                  key: const ValueKey('achievements-sound'),
                  icon: Icons.volume_up_outlined,
                  title: l.achievementsSoundSwitch,
                  value: on,
                  onChanged: c.setSoundEnabled,
                ),
              ),
            ],
          ),
        ),
    ];
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        8,
        d.pageInsets.right,
        d.bottomOf(context) + 24,
      ),
      itemCount: rows.length,
      itemBuilder: (context, i) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: SizedBox(width: double.infinity, child: rows[i]),
        ),
      ),
    );
  }
}

const _rowRadius = 20.0;

/// The shape of a row: the picture, words, and what stands on the right.
class _RowShape extends StatelessWidget {
  const _RowShape({
    required this.picture,
    required this.title,
    required this.note,
    this.focused = false,
    this.faded = false,
    this.below,
    this.right = const [],
  });

  final Widget picture;
  final String title;
  final String note;
  final bool focused;
  final bool faded;
  final Widget? below;
  final List<(String, Color)> right;

  @override
  Widget build(BuildContext context) {
    final tv = KDensity.of(context).isTv;
    final text = Theme.of(context).textTheme;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final quiet = focused ? KColors.textPrimary : KColors.textSecondary;
    final small = tv ? text.bodyMedium : text.bodySmall;
    final marks = [
      for (final (t, c) in right)
        Text(
          t,
          style: small?.copyWith(color: focused ? KColors.textPrimary : c),
        ),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        color: KColors.overlay(focused ? .12 : 0),
        borderRadius: BorderRadius.circular(_rowRadius),
      ),
      child: Padding(
        padding: EdgeInsets.all(tv ? 12 : 10),
        child: Row(
          children: [
            picture,
            SizedBox(width: tv ? 20 : 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: text.titleMedium?.copyWith(
                      color: faded && !focused ? KColors.textSecondary : null,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    note,
                    style: (tv ? text.bodyLarge : text.bodyMedium)?.copyWith(
                      color: quiet,
                    ),
                  ),
                  if (below case final b?)
                    Padding(padding: const EdgeInsets.only(top: 3), child: b),
                  if (narrow && marks.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Wrap(spacing: 12, children: marks),
                    ),
                ],
              ),
            ),
            if (!narrow && marks.isNotEmpty)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 24),
                // One width: the bars of all rows end at the same place.
                child: SizedBox(
                  width: tv ? 150 : 108,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: marks,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One achievement: when it was unlocked, or how far it is.
class AchievementRow extends StatelessWidget {
  const AchievementRow({
    super.key,
    required this.achievement,
    this.autofocus = false,
  });

  final Achievement achievement;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final a = achievement;
    final l = context.l10n;
    final tv = KDensity.of(context).isTv;
    final text = Theme.of(context).textTheme;
    final date = switch (a.unlockedAt) {
      final at? => DateFormat.yMMMd(
        Localizations.localeOf(context).toLanguageTag(),
      ).format(at),
      null => null,
    };
    final counts = !a.unlocked && a.need > 1;
    final level = achievementLevelName(l, a.level);
    final progress = l.achievementProgress(a.have, a.need);
    return Padding(
      padding: EdgeInsets.only(bottom: tv ? 12 : 8),
      child: KFocusable(
        autofocus: autofocus,
        // Read on a TV with the remote; elsewhere there is nothing to press.
        focusable: tv,
        focusScale: 1.01,
        light: false,
        radius: _rowRadius,
        semanticLabel: [
          a.title,
          a.text,
          level,
          ?date,
          if (counts) progress,
        ].join('. '),
        builder: (context, focused) => ExcludeSemantics(
          child: _RowShape(
            picture: AchievementIcon(achievement: a, size: tv ? 76 : 64),
            title: a.title,
            note: a.text,
            focused: focused,
            faded: !a.unlocked,
            right: [
              if (date != null) (date, KColors.textSecondary),
              (level, KColors.textSecondary),
            ],
            // How far it is stands on the ring of its picture.
            below: counts
                ? Text(
                    progress,
                    style: (tv ? text.bodyMedium : text.bodySmall)?.copyWith(
                      color: focused
                          ? KColors.textPrimary
                          : KColors.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

/// All secret ones in one row: neither names nor pictures.
class _HiddenRow extends StatelessWidget {
  const _HiddenRow({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tv = KDensity.of(context).isTv;
    final size = tv ? 76.0 : 64.0;
    return KFocusable(
      key: const ValueKey('achievements-hidden'),
      focusable: tv,
      focusScale: 1.01,
      light: false,
      radius: _rowRadius,
      semanticLabel:
          '${l.achievementsHidden(count)}. ${l.achievementsHiddenText}',
      builder: (context, focused) => ExcludeSemantics(
        child: _RowShape(
          picture: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: KColors.overlay(.05),
              shape: BoxShape.circle,
              border: Border.all(color: KColors.overlay(.12)),
            ),
            child: Text(
              '+$count',
              style: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(color: KColors.textSecondary),
            ),
          ),
          title: l.achievementsHidden(count),
          note: l.achievementsHiddenText,
          focused: focused,
          faded: true,
        ),
      ),
    );
  }
}

/// The achievements of one title, only where it has some: how many are
/// unlocked and their pictures, the rest in grey; opens the list.
class ItemAchievements extends StatelessWidget {
  const ItemAchievements({
    super.key,
    required this.itemId,
    required this.section,
  });

  final String itemId;

  /// Puts the strip under the heading of the page.
  final Widget Function(String title, Widget strip) section;

  @override
  Widget build(BuildContext context) => _Reader(
    key: ValueKey('achievements-of-$itemId'),
    read: (c) => c.of(itemId),
    builder: (context, view, all) {
      if (all == null || all.isEmpty) return const SizedBox.shrink();
      final l = context.l10n;
      final d = KDensity.of(context);
      final padding = d.pageInsets.copyWith(top: 0, bottom: 0);
      if (view != AchievementsView.full) {
        return section(
          l.achievementsTitle,
          Padding(
            padding: padding,
            child: const AchievementSilhouettes(count: 2),
          ),
        );
      }
      final s = sortAchievements(all);
      final size = d.isTv ? 72.0 : 56.0;
      return section(
        l.achievementsTitle,
        Padding(
          padding: padding,
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: KFocusable(
                key: const ValueKey('item-achievements'),
                focusScale: 1.01,
                light: false,
                radius: 24,
                semanticLabel:
                    '${l.achievementsTitle}. '
                    '${l.achievementsCount(s.unlocked.length, all.length)}',
                onActivate: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AchievementsScreen(itemId: itemId),
                  ),
                ),
                builder: (context, focused) => ExcludeSemantics(
                  child: Container(
                    padding: EdgeInsets.all(d.isTv ? 20 : 16),
                    decoration: BoxDecoration(
                      color: KColors.overlay(focused ? .12 : .06),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _Summary(all: all),
                        const SizedBox(height: 16),
                        LayoutBuilder(
                          builder: (context, box) {
                            const gap = 10.0;
                            final fit = ((box.maxWidth + gap) / (size + gap))
                                .floor()
                                .clamp(1, 12);
                            final shown = [...s.unlocked, ...s.locked];
                            final rest = all.length - shown.length;
                            final cut = shown.length + (rest > 0 ? 1 : 0) > fit
                                ? fit - 1
                                : shown.length;
                            final more = all.length - cut;
                            return Row(
                              children: [
                                for (final a in shown.take(cut))
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      end: gap,
                                    ),
                                    child: AchievementIcon(
                                      achievement: a,
                                      size: size,
                                    ),
                                  ),
                                if (more > 0)
                                  SizedBox.square(
                                    dimension: size,
                                    child: Center(
                                      child: Text(
                                        '+$more',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium
                                            ?.copyWith(
                                              color: KColors.textSecondary,
                                            ),
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Shapes of rows without a word about what they are.
class AchievementSilhouettes extends StatelessWidget {
  const AchievementSilhouettes({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: KColors.overlay(.16),
        borderRadius: BorderRadius.circular(height / 2),
      ),
    );
    return ExcludeSemantics(
      child: ImageFiltered(
        key: const ValueKey('achievement-silhouettes'),
        imageFilter: ImageFilter.blur(sigmaX: 7, sigmaY: 7),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Column(
            children: [
              for (var i = 0; i < count; i++)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: achievementColor(
                            AchievementLevel.values[(i * 3 + 2) %
                                AchievementLevel.values.length],
                          ).withValues(alpha: .6),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          bar(130 + (i * 37) % 50, 14),
                          const SizedBox(height: 12),
                          bar(170 + (i * 53) % 60, 10),
                        ],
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

class _Invitation extends StatelessWidget {
  const _Invitation();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        8,
        d.pageInsets.right,
        d.bottomOf(context) + 24,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            children: [
              MoonLamp(size: d.isTv ? 150 : 200, rise: true),
              Semantics(
                header: true,
                child: Text(
                  l.achievementsInviteTitle,
                  style: text.headlineLarge,
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                l.achievementsInviteText,
                textAlign: TextAlign.center,
                style: text.bodyLarge?.copyWith(color: KColors.textSecondary),
              ),
              const SizedBox(height: 16),
              const KinolunePlusAccountSlot(invite: true),
              const SizedBox(height: 24),
              const AchievementSilhouettes(count: 4),
            ],
          ),
        ),
      ),
    );
  }
}
