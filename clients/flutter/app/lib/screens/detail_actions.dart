// SPDX-License-Identifier: MPL-2.0
//
// The buttons of a movie and a show page (DSN-038, the owner's note 8 of
// 2026-12-09; Apple TV app): one row — the main «Смотреть» / «Продолжить»,
// «Трейлер», round icon buttons «В избранное» and «Просмотрено» (on the
// movie also «Скачать», and «На телевизор» while a cast device is found)
// and «•••». On a phone the main button takes the whole width and the rest
// is one row under it. The «•••» is the UI-063 glass menu without a
// preview: under the button on a phone, a tablet or a computer, a glass
// sheet in the middle of the screen on a TV. Its sections, in the same
// order on every page: «Просмотр» («С начала»; the movie's download in
// words while there is a copy; «На телевизор» on a phone), «Серии»
// (episode order, «Скачать сезон»), «Медиатека» («Исправить
// распознавание», then the watched marks), then the red «Удалить сезон» /
// «Удалить» last. Nothing the two rows of buttons had is gone: every
// action is a button of the row or an entry of the menu, with the key it
// had (tests, the test catalog).

import 'dart:async';

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaAnimatedSize, PaGlass, PaGlassLevel, PaMoonRing, PaMotion;

import 'package:pa_player/pa_player.dart' show MinTapTarget;

import '../cast/cast_controller.dart';
import '../cast/cast_platform.dart' show CastDevice;
import '../cast/cast_ui.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../offline/offline_downloads.dart' show OfflineState;
import '../offline/offline_ui.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/long_press_menu.dart';
import 'media_delete_ui.dart' show MediaDeleteOffer;

/// Key of the «•••» button of a movie or show page.
const detailMoreKey = ValueKey('detail-more');

/// Key of the round «Просмотрено» button.
const detailWatchedKey = ValueKey('detail-watched');

/// Key of the round «В избранное» button.
const detailFavoriteKey = ValueKey('detail-favorite');

/// Key of «Исправить распознавание» in the «•••» menu.
const detailFixMatchKey = ValueKey('detail-fix-match');

/// Key of «Отметить просмотренным» / «непросмотренным» of a movie in the
/// «•••» menu.
const detailMenuWatchedKey = ValueKey('detail-menu-watched');

/// Key of «С начала» on the movie page (the show's is `show-start-over`).
const detailStartOverKey = ValueKey('detail-start-over');

/// One entry of the «•••» menu.
@immutable
class DetailMenuEntry {
  const DetailMenuEntry({
    required this.key,
    required this.icon,
    required this.label,
    required this.onPick,
    this.note,
    this.enabled = true,
    this.destructive = false,
    this.selected,
  });

  final Key key;

  /// None: only the words (an order that is not the chosen one).
  final IconData? icon;

  /// One of several to choose from: the chosen one has the tick and the first
  /// focus. Null: an action.
  final bool? selected;
  final String label;

  /// A short grey mark after the label (the current episode order).
  final String? note;
  final bool enabled;

  /// Red; the action asks before it deletes anything.
  final bool destructive;
  final FutureOr<void> Function() onPick;
}

/// A group of entries of the «•••» menu under an optional small [title].
@immutable
class DetailMenuSection {
  const DetailMenuSection(this.entries, {this.title});

  final String? title;
  final List<DetailMenuEntry> entries;
}

/// «Удалить» of a «•••» menu for [offer] (LIB-029): greyed out with «только
/// чтение» for a source that cannot be written, null when nothing deletes.
DetailMenuEntry? deleteMenuEntry(
  AppLocalizations l,
  MediaDeleteOffer offer, {
  required Key key,
  required IconData icon,
  required String label,
  required VoidCallback onPick,
}) => offer == MediaDeleteOffer.none
    ? null
    : DetailMenuEntry(
        key: key,
        icon: icon,
        label: label,
        destructive: true,
        enabled: offer == MediaDeleteOffer.offered,
        note: offer == MediaDeleteOffer.readOnly
            ? l.libraryDeleteReadOnlyNote
            : null,
        onPick: onPick,
      );

/// Runs [action] of a page's button; a failure is logged and shown as the
/// usual snack («Не получилось…»). True when it went through.
Future<bool> runDetailAction(
  BuildContext context,
  String what,
  Future<void> Function() action,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final failed = context.l10n.detailActionFailed;
  try {
    await action();
    return true;
  } catch (e) {
    debugPrint('$what failed: $e');
    messenger?.showSnackBar(SnackBar(content: Text(failed)));
    return false;
  }
}

/// The global box of [context], where the menu of a button opens.
Rect? detailBoxOf(BuildContext? context) {
  final box = context?.findRenderObject();
  if (box is! RenderBox || !box.hasSize || !box.attached) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Opens the «•••» menu of a page at [anchor] and runs the picked entry.
/// Empty sections are left out. Focus comes back to the button that opened
/// it (the route restores it).
Future<void> showDetailMenu(
  BuildContext context, {
  required String label,
  required List<DetailMenuSection> sections,
  Rect? anchor,
}) async {
  final kept = [
    for (final s in sections)
      if (s.entries.isNotEmpty) s,
  ];
  if (kept.isEmpty) return;
  final picked = await showLongPressMenu<DetailMenuEntry>(
    context,
    label: label,
    anchor: anchor,
    sections: [
      for (final s in kept)
        [
          for (final e in s.entries)
            LongPressMenuAction<DetailMenuEntry>(
              value: e,
              key: e.key,
              icon: e.icon,
              label: e.label,
              note: e.note,
              enabled: e.enabled,
              destructive: e.destructive,
              selected: e.selected,
            ),
        ],
    ],
    sectionTitles: [for (final s in kept) s.title],
  );
  if (picked == null || !context.mounted) return;
  await picked.onPick();
}

/// A round icon button of the row (Apple TV app): «В избранное»,
/// «Просмотрено», «На телевизор», «•••». [label] is its name for screen
/// readers and its tooltip; [selected] fills the icon (in favourites,
/// watched) and tells screen readers it is on; [progress] draws a ring
/// round the icon (a download, 0..1; [busy] without a share yet).
class DetailRoundButton extends StatelessWidget {
  const DetailRoundButton({
    super.key,
    required this.icon,
    required this.label,
    this.selectedIcon,
    this.selected,
    this.progress,
    this.busy = false,
    this.onPressed,
    this.picture,
    this.focusNode,
    this.autofocus = false,
    this.size,
  });

  /// Smaller than usual (beside tabs); the finger still has its 48 points.
  final double? size;

  final FocusNode? focusNode;
  final bool autofocus;

  /// Stands instead of [icon] (the picture of an account).
  final Widget? picture;

  /// A share done, drawn as a ring.
  final double? progress;

  /// A ring without a share (being prepared).
  final bool busy;

  final IconData icon;

  /// The icon while [selected] is true.
  final IconData? selectedIcon;
  final String label;

  /// Null: not a toggle.
  final bool? selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final size = this.size ?? (d.isTv ? 42.0 : 44.0);
    final on = selected ?? false;
    // One that is chosen but has no filled sign lies under the lens.
    final lens = on && selectedIcon == null && picture == null;
    final button = Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: KFocusable(
        onActivate: onPressed,
        focusNode: focusNode,
        autofocus: autofocus,
        focusScale: d.focusScaleButton,
        radius: 999,
        light: false,
        selected: selected,
        semanticLabel: label,
        builder: (context, focused) {
          final bg = focused
              ? KColors.focusFill
              : lens
              ? KColors.onArt.withValues(alpha: .2)
              : GlassGroup.of(context)
              ? Colors.transparent
              : KColors.onArt.withValues(alpha: .12);
          final fg = focused ? KColors.focusLabel : KColors.onArt;
          // DSN-067: a sign without a word cannot be read from three metres:
          // in the focus of a TV the circle opens into a capsule that says
          // what it does.
          final opens = d.isTv && this.size == null;
          final sign = SizedBox.square(
            dimension: size,
            child: ExcludeSemantics(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (progress != null || busy)
                    Padding(
                      padding: const EdgeInsets.all(3),
                      child: SizedBox.expand(
                        child: Semantics(
                          key: const ValueKey('detail-round-progress'),
                          value: busy || progress == null
                              ? null
                              : '${(progress! * 100).round()}%',
                          child: PaMoonRing(
                            busy: busy,
                            progress: busy ? null : progress,
                            inset: 2,
                          ),
                        ),
                      ),
                    ),
                  if (picture case final p?)
                    p
                  else
                    _Turn(
                      on: on,
                      child: Icon(
                        on ? (selectedIcon ?? icon) : icon,
                        color: fg,
                        size: (progress != null || busy)
                            ? d.type.callout + 2
                            : d.type.callout + 8,
                      ),
                    ),
                ],
              ),
            ),
          );
          final motion = PaMotion.of(context);
          return AnimatedContainer(
            duration: KMotion.focus,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(size / 2),
            ),
            child: !opens
                ? sign
                : PaAnimatedSize(
                    duration: motion.duration(KMotion.focus),
                    curve: Curves.easeOutCubic,
                    alignment: AlignmentDirectional.centerStart,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        sign,
                        if (focused)
                          ExcludeSemantics(
                            child: Padding(
                              padding: const EdgeInsetsDirectional.only(
                                end: 18,
                              ),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 240,
                                ),
                                child: Text(
                                  label,
                                  key: const ValueKey('detail-round-word'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: d.type.callout,
                                    fontWeight: FontWeight.w600,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          );
        },
      ),
    );
    return this.size == null
        ? button
        : MinTapTarget(enabled: d.isPhone, child: button);
  }
}

/// A sign that is turned on or off answers on a spring: it swells past its
/// size and settles (DSN-054). Still with «Reduce motion».
class _Turn extends StatefulWidget {
  const _Turn({required this.on, required this.child});

  final bool on;
  final Widget child;

  @override
  State<_Turn> createState() => _TurnState();
}

class _TurnState extends State<_Turn> with SingleTickerProviderStateMixin {
  late final _scale = AnimationController.unbounded(vsync: this, value: 1);

  @override
  void didUpdateWidget(_Turn old) {
    super.didUpdateWidget(old);
    if (old.on == widget.on || PaMotion.of(context).reduceMotion) return;
    _scale.animateWith(
      SpringSimulation(
        SpringDescription.withDampingRatio(mass: 1, stiffness: 520, ratio: .42),
        widget.on ? .62 : .84,
        1,
        0,
      ),
    );
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ScaleTransition(scale: _scale, child: widget.child);
}

/// The «•••» button: opens [sections] as the glass menu under itself.
class DetailMoreButton extends StatelessWidget {
  const DetailMoreButton({
    super.key = detailMoreKey,
    required this.title,
    required this.sections,
  });

  /// The page's title, for the menu's name («Действия: …»).
  final String title;

  /// Built when the menu opens, so entries show the state of that moment.
  final List<DetailMenuSection> Function() sections;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Builder(
      builder: (context) => DetailRoundButton(
        icon: Icons.more_horiz_rounded,
        label: l.detailMenuMore,
        onPressed: () => unawaited(
          showDetailMenu(
            context,
            label: l.commonCardMenuLabel(title),
            anchor: detailBoxOf(context),
            sections: sections(),
          ),
        ),
      ),
    );
  }
}

/// «Скачать» as a round button of the movie page (NET-019; the Apple TV
/// app's download button): the icon follows the copy, a ring shows its
/// share while it downloads; the label (tooltip, screen readers) says
/// «В очереди», «Загрузка 45 %», «Загружено». Nothing for a local file or
/// without the core.
class OfflineRoundButton extends StatelessWidget {
  const OfflineRoundButton({
    super.key = const ValueKey('offline-button'),
    required this.item,
    this.versions = const [],
  });

  final LibraryItem item;
  final List<MediaVersion> versions;

  @override
  Widget build(BuildContext context) {
    final offline = Services.of(context).offline;
    if (offline == null || !offlineCapable(item)) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: offline,
      builder: (context, _) {
        final (icon, label) = offlineItemLook(context, offline, item);
        final d = offline.stateOf(item.id);
        final running = d?.state == OfflineState.running;
        return DetailRoundButton(
          icon: icon,
          label: label,
          selected: d?.state == OfflineState.done,
          progress: running ? (d!.progress ?? 0) : null,
          busy: running && d!.preparing != null,
          onPressed: () =>
              offlineItemAction(context, offline, item, versions: versions),
        );
      },
    );
  }
}

/// The entry of the movie's download in the «•••» menu while there is a
/// copy (queued, downloading, paused, waiting, failed, done): its state in
/// words as the note (OFF-13), so it reads on a TV too, where the round
/// button has no tooltip. Null without a copy, for a local file or
/// without the core.
DetailMenuEntry? offlineMenuEntry(
  BuildContext context,
  LibraryItem item, {
  List<MediaVersion> versions = const [],
}) {
  final offline = Services.read(context).offline;
  if (offline == null || !offlineCapable(item)) return null;
  final d = offline.stateOf(item.id);
  if (d == null || d.state == OfflineState.cancelled) return null;
  final (icon, note) = offlineItemLook(context, offline, item);
  return DetailMenuEntry(
    key: const ValueKey('detail-menu-download'),
    icon: icon,
    label: context.l10n.offlineDownload,
    note: note,
    onPick: () => offlineItemAction(context, offline, item, versions: versions),
  );
}

/// Picks where to cast (the only device, else the picker) and runs
/// [onPick] with it; [anchor] places the picker.
Future<void> pickCastAndRun(
  BuildContext context,
  Rect? anchor,
  Future<void> Function(CastDevice device, Rect? anchor) onPick,
) async {
  final c = CastController.instance;
  final device = c.session == null && c.devices.length == 1
      ? c.devices.single
      : await pickCastDevice(context, c);
  if (device != null) await onPick(device, anchor);
}

/// «На телевизор» as a round button of the row (PLAY-012), while a cast
/// device is found.
class CastRoundButton extends StatelessWidget {
  const CastRoundButton({super.key, required this.onPick});

  final Future<void> Function(CastDevice device, Rect? anchor) onPick;

  @override
  Widget build(BuildContext context) {
    final c = CastController.instance;
    return Builder(
      builder: (context) => DetailRoundButton(
        key: const ValueKey('detail-cast'),
        icon: c.session != null
            ? Icons.cast_connected_rounded
            : Icons.cast_rounded,
        label: context.l10n.castDetailButton,
        onPressed: () => pickCastAndRun(context, anchorOf(context), onPick),
      ),
    );
  }
}

/// «На телевизор» as an entry of the «•••» menu: on a phone, where the
/// row has no room for it.
DetailMenuEntry castMenuEntry(
  BuildContext context,
  Future<void> Function(CastDevice device, Rect? anchor) onPick,
) {
  final c = CastController.instance;
  return DetailMenuEntry(
    key: const ValueKey('detail-menu-cast'),
    icon: c.session != null ? Icons.cast_connected_rounded : Icons.cast_rounded,
    label: context.l10n.castDetailButton,
    onPick: () => pickCastAndRun(context, null, onPick),
  );
}

/// The row of a page's buttons: [primary] first, then the pill buttons of
/// [secondary] («Трейлер»), then the round ones of [round] («•••» last).
/// One row on a tablet, a computer and a TV (it wraps only when the window
/// is too narrow). On a phone [primary] takes the whole width and the
/// rest is one row under it (DSN-038: not two uneven rows); pass the
/// primary button with `expand: d.isPhone`.
class DetailActionRow extends StatelessWidget {
  const DetailActionRow({
    super.key,
    required this.primary,
    this.secondary = const [],
    this.round = const [],
    this.oneRow = false,
  });

  final Widget? primary;
  final List<Widget> secondary;
  final List<Widget> round;

  /// One row on a phone too: the words stand beside a cover (DSN-054).
  final bool oneRow;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final gap = d.isPhone ? 10.0 : 16.0;
    if (d.isCompact(context) && !oneRow) {
      return Column(
        key: const ValueKey('detail-actions'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (primary case final p?) ...[p, SizedBox(height: gap + 4)],
          Wrap(
            spacing: gap,
            runSpacing: gap,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ...secondary,
              // A long word or a running time among them (a recording) makes
              // them smaller rather than leave the screen.
              if (round.isNotEmpty)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: GlassGroup(children: round),
                ),
            ],
          ),
        ],
      );
    }
    // DSN-067: on a TV every circle is of one group and the row is one line,
    // also when one of them has opened into its word.
    final (words, signs) = d.isTv
        ? (
            [
              for (final w in secondary)
                if (w is! DetailRoundButton) w,
            ],
            [...secondary.whereType<DetailRoundButton>(), ...round],
          )
        : (secondary, round);
    final row = Wrap(
      key: const ValueKey('detail-actions'),
      spacing: gap,
      runSpacing: gap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ?primary,
        ...words,
        if (signs.isNotEmpty) GlassGroup(children: signs),
      ],
    );
    if (!d.isTv) return row;
    return OverflowBox(
      alignment: AlignmentDirectional.centerStart,
      fit: OverflowBoxFit.deferToChild,
      minWidth: 0,
      maxWidth: MediaQuery.sizeOf(context).width - d.pageInsets.horizontal,
      child: row,
    );
  }
}

/// The round buttons of a page on one piece of glass (DSN-053): one lens
/// over the picture instead of three or four. It is a background, not a
/// wrapper: a focused button grows past its edge.
class GlassGroup extends StatelessWidget {
  const GlassGroup({super.key, required this.children, this.inset = 4});

  /// Between the edge of the glass and the buttons.
  final double inset;

  final List<Widget> children;

  /// Whether a button lies on the glass of a group.
  static bool of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<OnGlass>() != null;

  @override
  Widget build(BuildContext context) => OnGlass(
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: PaGlass(
            level: PaGlassLevel.thin,
            // The main button beside it is the one to look at.
            edge: KDensity.of(context).isTv ? .5 : 1,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(inset),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: children,
          ),
        ),
      ],
    ),
  );
}

/// Marks round buttons that lie on glass already: they have no disc of
/// their own at rest.
class OnGlass extends InheritedWidget {
  const OnGlass({super.key, required super.child});

  @override
  bool updateShouldNotify(OnGlass old) => false;
}
