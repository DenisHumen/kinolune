// SPDX-License-Identifier: MPL-2.0
//
// The quick menu of the TV mode (DSN-064, docs/design/tv-mode.md 10.10): one
// panel over whatever page is open, for «how do I get out of here», the
// sound, the size, who is watching. It opens from the clock in the top bar,
// the menu button of a gamepad and «Back» on Home of a computer, always on
// the same first line, so the hand learns the way.
//
// It shows only what works on this device: no tile leads nowhere.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;
import 'package:pa_player/pa_player.dart'
    show SleepTimerController, SleepTimerOption;
import 'package:pa_player/pa_player.dart' show PlayerLoudness;

import '../../integration/player.dart';
import '../../l10n/l10n.dart';
import '../../notices/in_app_notices.dart';
import '../../platform/app_menu.dart' show AppMenuModel, ShellMenuActions;
import '../../profiles/profile_avatar.dart' show profileName;
import '../../profiles/profile_picker.dart';
import '../../screens/audio_output_settings.dart';
import '../../services/app_services.dart';
import '../../shell/app_shell.dart' show AppShellState, Section;
import '../../theme/kinolune_theme.dart' show KMotion;
import '../../widgets/focusable.dart';
import '../parts/tv_parts.dart';
import '../tv_mode.dart';
import '../tv_root.dart';

/// Opens the quick menu over the pages or the film, or closes it. False where
/// there is no TV mode.
bool toggleTvQuickMenu(TvRootState? root) {
  if (root == null) return false;
  if (root.shows(TvSlot.quickMenu)) {
    root.hide(TvSlot.quickMenu);
    return true;
  }
  final menu = GlobalKey<TvQuickMenuState>();
  return root.show(
    TvSlot.quickMenu,
    (_) => TvQuickMenu(key: menu, close: () => root.hide(TvSlot.quickMenu)),
    onBack: () => menu.currentState?.back() ?? false,
  );
}

/// The way to the menu from the sheet of a film (DSN-064); null outside the
/// TV mode.
VoidCallback? quickMenuOverFilm(BuildContext context) {
  final root = TvRoot.maybeOf(context);
  return root == null
      ? null
      // The sheet closes first and gives the remote back to the film.
      : () => WidgetsBinding.instance.addPostFrameCallback((_) {
          if (root.mounted) toggleTvQuickMenu(root);
        });
}

/// What a tile lets choose from, right in the panel.
enum _Choice { sound, timer, size, notices }

class TvQuickMenu extends StatefulWidget {
  const TvQuickMenu({super.key, required this.close});

  final VoidCallback close;

  @override
  State<TvQuickMenu> createState() => TvQuickMenuState();
}

class TvQuickMenuState extends State<TvQuickMenu> {
  _Choice? _open;

  /// The tile the focus goes back to after a choice.
  _Choice? _from;

  /// Over a film: what the sheet of the player has, and what would act under
  /// the film or after it, is not here.
  final _film = PlayerScreen.anyOpen.value;

  @override
  void initState() {
    super.initState();
    PlayerScreen.anyOpen.addListener(_filmChanged);
    _showFocused();
  }

  /// The film ended under the menu, or began: these lines are for another
  /// place.
  void _filmChanged() {
    if (PlayerScreen.anyOpen.value != _film) widget.close();
  }

  @override
  void dispose() {
    PlayerScreen.anyOpen.removeListener(_filmChanged);
    super.dispose();
  }

  /// What takes the focus by itself is brought into sight: with a large
  /// interface the lines are more than the panel holds.
  void _showFocused() {
    final frames = WidgetsBinding.instance;
    // The focus settles after the frame that asked for it.
    frames.addPostFrameCallback(
      (_) => frames
        ..addPostFrameCallback((_) {
          final at = FocusManager.instance.primaryFocus?.context;
          if (!mounted || at == null || !at.mounted) return;
          if (at.findAncestorStateOfType<TvQuickMenuState>() != this) return;
          for (final edge in const [
            ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          ]) {
            unawaited(Scrollable.ensureVisible(at, alignmentPolicy: edge));
          }
        })
        ..scheduleFrame(),
    );
  }

  /// «Back» inside of the menu: out of a choice first.
  bool back() {
    final open = _open;
    if (open == null) return false;
    setState(() {
      _from = open;
      _open = null;
    });
    _showFocused();
    return true;
  }

  void _show(_Choice choice) {
    setState(() => _open = choice);
    _showFocused();
  }

  /// Closes the menu, then does [action]: the page under it has the remote
  /// again.
  void _leave(FutureOr<void> Function() action) {
    widget.close();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(() async {
        await action();
      }()),
    );
  }

  /// The shell, unless a page of the whole app is over it (a form with
  /// unsaved words): what changes under that page would not be seen.
  static AppShellState? get _shell {
    final shell = AppMenuModel.instance.shell;
    if (shell == null || !shell.mounted) return null;
    return ModalRoute.of(shell.context)?.isCurrent ?? true ? shell : null;
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final height = MediaQuery.sizeOf(context).height;
    // 115 and 130 %: the canvas is lower and the clock takes one line.
    final tight = height < 500;
    final rows = height < 440;
    final motion = PaMotion.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            key: const ValueKey('tv-quick-menu-away'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.close,
            child: ColoredBox(color: TvColours.room.withValues(alpha: .6)),
          ),
        ),
        Positioned(
          right: tvPx(80),
          top: tvPx(60),
          bottom: tvPx(60),
          width: tvPx(560),
          child: TweenAnimationBuilder<double>(
            // Out of the clock it was opened from.
            tween: Tween(begin: 0, end: 1),
            duration: motion.duration(KMotion.focus),
            curve: Curves.easeOutCubic,
            builder: (context, t, child) => Opacity(
              opacity: t,
              child: Transform.scale(
                scale: .96 + .04 * t,
                alignment: Alignment.topRight,
                child: child,
              ),
            ),
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: context.l10n.tvQuickMenu,
              child: TvGlass(
                key: const ValueKey('tv-quick-menu'),
                place: TvGlassPlace.menu,
                padding: EdgeInsets.all(tvPx(32)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Clock(now: services.clock, oneLine: tight),
                    if (!_film) const _Playing(),
                    // A TV box is as loud as its television.
                    if (services.tvMode.on) _Volume(services.loudness),
                    SizedBox(height: tvPx(16)),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, box) => SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: box.maxHeight,
                            ),
                            child: IntrinsicHeight(
                              child: switch (_open) {
                                null => _first(context, services, rows: rows),
                                final choice => _choice(
                                  context,
                                  services,
                                  choice,
                                ),
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _first(
    BuildContext context,
    AppServices services, {
    required bool rows,
  }) {
    final l = context.l10n;
    final window = services.tvMode.on;
    final shell = _shell;
    final profile = services.profileControl.active;
    final tiles = <Widget Function({required bool autofocus})>[
      if (!_film && audioPassthroughAvailable)
        ({required autofocus}) => ValueListenableBuilder<AudioOutputMode>(
          valueListenable: services.audioOutputMode,
          builder: (_, mode, _) => _Tile(
            key: const ValueKey('tv-quick-sound'),
            icon: Icons.surround_sound_outlined,
            title: l.settingsAudioOutput,
            // The short word; what it means stands beside the options.
            value: _sound(l, mode).split(' (').first,
            row: rows,
            autofocus: _from == _Choice.sound || autofocus,
            onTap: () => _show(_Choice.sound),
          ),
        ),
      if (!_film)
        ({required autofocus}) => ListenableBuilder(
          listenable: services.sleepTimer,
          builder: (_, _) => _Tile(
            key: const ValueKey('tv-quick-timer'),
            icon: Icons.bedtime_outlined,
            title: l.audiobookSleepTimer,
            value: _timer(l, services.sleepTimer),
            row: rows,
            autofocus: _from == _Choice.timer || autofocus,
            onTap: () => _show(_Choice.timer),
          ),
        ),
      ({required autofocus}) => _Tile(
        key: const ValueKey('tv-quick-size'),
        icon: Icons.format_size_rounded,
        title: l.tvModeSize,
        value: _size(l, services.tvMode.interfaceSize),
        row: rows,
        autofocus: _from == _Choice.size || autofocus,
        onTap: () => _show(_Choice.size),
      ),
      if (!_film)
        ({required autofocus}) => ListenableBuilder(
          listenable: services.notices,
          builder: (_, _) => _Tile(
            key: const ValueKey('tv-quick-notices'),
            icon: Icons.notifications_none_rounded,
            title: l.tvNotices,
            value: services.notices.kept.isEmpty
                ? l.tvNoticesEmpty
                : '${services.notices.kept.length}',
            row: rows,
            autofocus: _from == _Choice.notices || autofocus,
            onTap: () => _show(_Choice.notices),
          ),
        ),
      if (shell != null && services.profileControl.all.length > 1)
        ({required autofocus}) => _Tile(
          key: const ValueKey('tv-quick-profile'),
          icon: Icons.account_circle_outlined,
          title: l.profilesWhoIsWatching,
          value: services.profileControl.guest
              ? l.profilesGuest
              : profile == null
              ? null
              : profileName(l, profile),
          row: rows,
          autofocus: autofocus,
          onTap: () => _leave(() {
            Navigator.of(shell.context, rootNavigator: true)
                .push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ProfilePickerScreen(),
                  ),
                )
                .ignore();
          }),
        ),
      if (shell != null)
        ({required autofocus}) => _Tile(
          key: const ValueKey('tv-quick-settings'),
          icon: Icons.settings_outlined,
          title: l.navSettings,
          row: rows,
          autofocus: autofocus,
          onTap: () => _leave(() => shell.openSection(Section.settings)),
        ),
    ];
    final gap = SizedBox.square(dimension: tvPx(16));
    // The way out is the first thing on a computer, a tile on a TV box.
    final home = window && _from == null;
    final built = [
      for (final (i, tile) in tiles.indexed)
        tile(autofocus: i == 0 && !window && _from == null),
    ];
    return Column(
      key: const ValueKey('tv-quick-first'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rows)
          for (final t in built) ...[t, gap]
        else
          for (var i = 0; i < built.length; i += 2) ...[
            // Two of one height; the last one of an odd number is wide.
            if (i + 1 < built.length)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: built[i]),
                    gap,
                    Expanded(child: built[i + 1]),
                  ],
                ),
              )
            else
              built[i],
            gap,
          ],
        const Spacer(),
        if (window) ...[
          _Pill(
            key: const ValueKey('tv-quick-window'),
            icon: Icons.close_fullscreen_rounded,
            label: l.tvBackToWindow,
            height: tvPx(96),
            autofocus: home,
            onTap: () => _leave(services.tvMode.toggle),
          ),
          gap,
        ],
        _Pill(
          key: const ValueKey('tv-quick-exit'),
          icon: Icons.power_settings_new_rounded,
          label: l.tvExitApp,
          height: tvPx(66),
          onTap: () => _leave(
            services.tvMode.supported
                ? ShellMenuActions.leaveApp
                : SystemNavigator.pop,
          ),
        ),
      ],
    );
  }

  Widget _choice(BuildContext context, AppServices services, _Choice choice) {
    final l = context.l10n;
    return switch (choice) {
      _Choice.sound => _Options<AudioOutputMode>(
        title: l.settingsAudioOutput,
        options: AudioOutputMode.values,
        value: services.audioOutputMode.value,
        label: (m) => _sound(l, m),
        onPick: (m) {
          unawaited(services.setAudioOutputMode(m));
          back();
        },
      ),
      _Choice.timer => _Options<SleepTimerOption>(
        title: l.audiobookSleepTimer,
        // «To the end of the episode» is asked for in the player.
        options: [
          for (final o in SleepTimerOption.values)
            if (o != SleepTimerOption.endOfItem) o,
        ],
        value: services.sleepTimer.option,
        label: (o) => switch (o.duration) {
          null => l.audiobookSleepOff,
          final d => l.audiobookSleepMinutes(d.inMinutes),
        },
        onPick: (o) {
          services.sleepTimer.set(o);
          back();
        },
      ),
      _Choice.notices => _Notices(
        notices: services.notices,
        onBack: back,
        onOpen: (n) {
          final page = _shell?.context;
          _leave(() async {
            if (page != null && page.mounted) {
              await services.notices.open(n, page);
            }
          });
        },
      ),
      _Choice.size => _Options<double>(
        title: l.tvModeSize,
        options: TvModeScale.sizes,
        value: services.tvMode.interfaceSize,
        label: (s) => _size(l, s),
        onPick: (s) {
          unawaited(services.tvMode.setInterfaceSize(s));
          back();
        },
      ),
    };
  }

  /// What is left of it, in whole minutes; the last one is «1».
  static String _timer(AppLocalizations l, SleepTimerController timer) {
    final left = timer.remaining;
    if (!timer.active || left == null) return l.audiobookSleepOff;
    return l.audiobookSleepMinutes((left.inSeconds / 60).ceil());
  }

  static String _sound(AppLocalizations l, AudioOutputMode mode) =>
      switch (mode) {
        AudioOutputMode.auto => l.settingsAudioOutputAuto,
        AudioOutputMode.decode => l.settingsAudioOutputDecode,
      };

  static String _size(AppLocalizations l, double size) =>
      l.tvModeSizeValue((size * 100).round());
}

/// The time now, told anew every minute.
class TvTime extends StatefulWidget {
  const TvTime({super.key, required this.now, required this.builder});

  final DateTime Function() now;
  final Widget Function(BuildContext context, DateTime now) builder;

  static String format(BuildContext context, DateTime now) =>
      MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(now),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );

  @override
  State<TvTime> createState() => _TvTimeState();
}

class _TvTimeState extends State<TvTime> {
  Timer? _next;

  @override
  void initState() {
    super.initState();
    _wait();
  }

  void _wait() {
    final now = widget.now();
    _next = Timer(
      Duration(milliseconds: 60000 - now.millisecondsSinceEpoch % 60000),
      () {
        if (!mounted) return;
        setState(() {});
        _wait();
      },
    );
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, widget.now());
}

TextStyle _text(
  double pixels, {
  Color color = TvColours.text,
  bool bold = false,
}) => TextStyle(
  fontSize: tvPx(pixels),
  height: 1.25,
  color: color,
  fontWeight: bold ? FontWeight.w600 : FontWeight.w500,
  fontFeatures: const [FontFeature.tabularFigures()],
);

class _Clock extends StatelessWidget {
  const _Clock({required this.now, required this.oneLine});

  final DateTime Function() now;
  final bool oneLine;

  @override
  Widget build(BuildContext context) => TvTime(
    now: now,
    builder: (context, now) {
      final time = Text(
        TvTime.format(context, now),
        style: _text(oneLine ? 38 : 52, bold: true),
      );
      final date = Text(
        DateFormat.MMMMEEEEd(Localizations.localeOf(context).toLanguageTag())
            .format(now),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _text(25, color: TvColours.textSecond),
      );
      return MergeSemantics(
        child: oneLine
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  time,
                  SizedBox(width: tvPx(20)),
                  Expanded(child: date),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [time, date],
              ),
      );
    },
  );
}

/// What plays, with a pause; nothing when nothing does.
class _Playing extends StatelessWidget {
  const _Playing();

  @override
  Widget build(BuildContext context) {
    final session = SystemMediaSession.instance;
    return ListenableBuilder(
      listenable: session.changes,
      builder: (context, _) {
        final info = session.active?.info;
        if (info == null || info.ended) return const SizedBox.shrink();
        final l = context.l10n;
        return Padding(
          padding: EdgeInsets.only(top: tvPx(16)),
          child: _Line(
            key: const ValueKey('tv-quick-playing'),
            height: tvPx(88),
            radius: tvPx(24),
            semanticLabel:
                '${info.title}, ${info.playing ? l.audiobookPause : l.commonPlay}',
            onTap: session.togglePlay,
            builder: (context, ink, second) => Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        info.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _text(29, color: ink),
                      ),
                      if (info.subtitle case final s? when s.isNotEmpty)
                        Text(
                          s,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _text(25, color: second),
                        ),
                    ],
                  ),
                ),
                Icon(
                  info.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: tvPx(44),
                  color: ink,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// «Left» and «Right» are quieter and louder, «OK» is silence and back.
class _Volume extends StatelessWidget {
  const _Volume(this.loudness);

  final PlayerLoudness loudness;

  /// A press; a held key repeats it.
  static const step = 5.0;

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final by = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowLeft => -step,
      LogicalKeyboardKey.arrowRight => step,
      _ => null,
    };
    if (by == null) return KeyEventResult.ignored;
    loudness.step(by);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: EdgeInsets.only(top: tvPx(16)),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: ValueListenableBuilder<double>(
          valueListenable: loudness,
          builder: (context, level, _) => Semantics(
            slider: true,
            value: '${level.round()} %',
            increasedValue: '${(level + step).clamp(0, 100).round()} %',
            decreasedValue: '${(level - step).clamp(0, 100).round()} %',
            onIncrease: () => loudness.step(step),
            onDecrease: () => loudness.step(-step),
            child: _Line(
              key: const ValueKey('tv-quick-volume'),
              height: tvPx(88),
              radius: tvPx(24),
              // The value of the slider says how loud it is.
              semanticLabel: l.tvVolume,
              onTap: loudness.toggle,
              builder: (context, ink, second) => Row(
                children: [
                  Icon(
                    level == 0
                        ? Icons.volume_off_rounded
                        : level < 50
                        ? Icons.volume_down_rounded
                        : Icons.volume_up_rounded,
                    size: tvPx(40),
                    color: ink,
                  ),
                  SizedBox(width: tvPx(24)),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(tvPx(6)),
                      child: SizedBox(
                        height: tvPx(8),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(color: ink.withValues(alpha: .24)),
                            FractionallySizedBox(
                              alignment: AlignmentDirectional.centerStart,
                              widthFactor: level / 100,
                              child: ColoredBox(color: ink),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: tvPx(24)),
                  SizedBox(
                    width: tvPx(84),
                    child: Text(
                      '${level.round()}',
                      textAlign: TextAlign.end,
                      style: _text(29, color: ink),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A matte surface the remote stands on.
class _Line extends StatelessWidget {
  const _Line({
    super.key,
    required this.height,
    required this.radius,
    required this.onTap,
    required this.builder,
    this.semanticLabel,
    this.autofocus = false,
    this.selected,
    this.padding,
  });

  final double height;
  final double radius;
  final VoidCallback onTap;
  final String? semanticLabel;
  final bool autofocus;
  final bool? selected;
  final EdgeInsetsGeometry? padding;
  final Widget Function(BuildContext context, Color ink, Color second) builder;

  @override
  Widget build(BuildContext context) => KFocusable(
    onActivate: onTap,
    autofocus: autofocus,
    semanticLabel: semanticLabel,
    selected: selected,
    radius: radius,
    // White is the focus here; nothing grows inside of the panel.
    focusScale: 1,
    light: false,
    shadow: false,
    frame: false,
    builder: (context, focused) => TvMatte(
      radius: radius,
      focused: focused,
      chosen: selected ?? false,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height),
        child: Padding(
          padding: padding ?? EdgeInsets.symmetric(horizontal: tvPx(24)),
          // The name of the line says the words in it (BUG-814).
          child: ExcludeSemantics(
            excluding: semanticLabel != null,
            child: builder(
              context,
              TvMatte.ink(focused: focused),
              focused ? TvColours.onFocusSecond : TvColours.textSecond,
            ),
          ),
        ),
      ),
    ),
  );
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.icon,
    required this.title,
    this.value,
    required this.row,
    required this.autofocus,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? value;

  /// 130 %: a line, not a square.
  final bool row;
  final bool autofocus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _Line(
    height: tvPx(row ? 104 : 136),
    radius: tvPx(24),
    autofocus: autofocus,
    semanticLabel: [title, ?value].join(', '),
    padding: EdgeInsets.symmetric(horizontal: tvPx(20), vertical: tvPx(12)),
    onTap: onTap,
    builder: (context, ink, second) {
      final words = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: row ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: _text(row ? 29 : 25, color: ink),
          ),
          if (value case final v?)
            Text(
              v,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _text(23, color: second),
            ),
        ],
      );
      final sign = Icon(icon, size: tvPx(36), color: ink);
      return row
          ? Row(
              children: [
                sign,
                SizedBox(width: tvPx(20)),
                Expanded(child: words),
              ],
            )
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                sign,
                SizedBox(height: tvPx(6)),
                words,
              ],
            );
    },
  );
}

class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.icon,
    required this.label,
    required this.height,
    required this.onTap,
    this.autofocus = false,
  });

  final IconData icon;
  final String label;
  final double height;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => _Line(
    height: height,
    radius: height / 2,
    autofocus: autofocus,
    semanticLabel: label,
    onTap: onTap,
    builder: (context, ink, _) => Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: tvPx(32), color: ink),
        SizedBox(width: tvPx(14)),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _text(31, color: ink),
          ),
        ),
      ],
    ),
  );
}

/// The options of a tile, in the place of the tiles.
/// What came while nobody looked, the newest first; «OK» does what its button
/// does in a window.
class _Notices extends StatelessWidget {
  const _Notices({
    required this.notices,
    required this.onOpen,
    required this.onBack,
  });

  final InAppNotices notices;
  final ValueChanged<InAppNotice> onOpen;
  final VoidCallback onBack;

  /// Under the words: a message said where its action is (BUG-687), and here
  /// it is.
  static String? _second(InAppNotice n, AppLocalizations l) =>
      (n.kind == InAppNoticeKind.message ? n.actionLabel : n.body)?.call(l);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: notices,
      builder: (context, _) {
        final kept = notices.kept;
        return Column(
          key: const ValueKey('tv-quick-notices-list'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: tvPx(16)),
              child: Text(l.tvNotices, style: _text(31)),
            ),
            if (kept.isEmpty)
              _Line(
                key: const ValueKey('tv-quick-notices-empty'),
                height: tvPx(88),
                radius: tvPx(24),
                autofocus: true,
                semanticLabel: l.tvNoticesEmpty,
                onTap: onBack,
                builder: (context, ink, _) =>
                    Text(l.tvNoticesEmpty, style: _text(29, color: ink)),
              ),
            for (final (i, n) in kept.indexed)
              Padding(
                padding: EdgeInsets.only(bottom: tvPx(12)),
                child: _Line(
                  key: ValueKey('tv-quick-notice-$i'),
                  // Large text of the system makes the line higher.
                  height: MediaQuery.textScalerOf(context)
                      .scale(tvPx(n.body == null ? 88 : 104)),
                  radius: tvPx(24),
                  autofocus: i == 0,
                  semanticLabel: [
                    n.title(l),
                    if (n.kind != InAppNoticeKind.message) ?n.body?.call(l),
                    ?n.actionLabel?.call(l),
                  ].join('. '),
                  onTap: () => onOpen(n),
                  builder: (context, ink, second) => Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        n.title(l),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _text(29, color: ink),
                      ),
                      if (_second(n, l) case final words?)
                        Text(
                          words,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _text(25, color: second),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Options<T> extends StatelessWidget {
  const _Options({
    required this.title,
    required this.options,
    required this.value,
    required this.label,
    required this.onPick,
  });

  final String title;
  final List<T> options;
  final T value;
  final String Function(T) label;
  final ValueChanged<T> onPick;

  @override
  Widget build(BuildContext context) => Column(
    key: ValueKey('tv-quick-options-$title'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: EdgeInsets.only(bottom: tvPx(16)),
        child: Text(title, style: _text(31)),
      ),
      for (final (i, o) in options.indexed)
        Padding(
          padding: EdgeInsets.only(bottom: tvPx(12)),
          child: _Line(
            key: ValueKey('tv-quick-option-$i'),
            height: tvPx(88),
            radius: tvPx(24),
            autofocus: o == value,
            selected: o == value,
            semanticLabel: label(o),
            onTap: () => onPick(o),
            builder: (context, ink, _) => Row(
              children: [
                Expanded(
                  child: Text(
                    label(o),
                    maxLines: 2,
                    style: _text(29, color: ink),
                  ),
                ),
                if (o == value)
                  Icon(Icons.check_rounded, size: tvPx(36), color: ink),
              ],
            ),
          ),
        ),
    ],
  );
}
