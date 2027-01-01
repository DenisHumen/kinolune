// SPDX-License-Identifier: MPL-2.0
//
// Building blocks of Settings and About (UI-016): a titled section panel and
// focusable rows that work with touch, mouse and the TV remote. DSN-054: the
// answer stands at the row — a name and what is chosen now, words only where
// a choice has a consequence; a focused row on TV is the light plaque.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion, PaWaiting;
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../theme/tv_colours.dart';
import 'focusable.dart';
import 'k_panel.dart';
import 'k_slider.dart';
import 'k_switch.dart';
import 'long_press_menu.dart';
import 'waiting.dart';
import 'whole_words.dart';

/// Space round the light plaque of a focused row on a TV. The plaque is the
/// focus of a row in a panel, as in the navigation and in menus: no line
/// round it (DSN-053); the ring is for what stands by itself.
/// The rows of a TV (docs/design/tv-mode.md 10.11), two pixels a point:
/// matte plates 8 px apart.
const tvRowMargin = EdgeInsets.symmetric(vertical: 2);
const tvRowRadius = 12.0;

/// What a row at rest lies on: matte on a TV, nothing elsewhere.
Color settingsRowColour(BuildContext context) => !KDensity.of(context).isTv
    ? KColors.overlay(0)
    : KColors.brightness == Brightness.dark
    ? TvColours.matte
    : KColors.overlay(.05);

/// The row the remote stands on: the words beside the rows tell it whole.
class SettingsTvAim extends InheritedWidget {
  const SettingsTvAim({super.key, required this.row, required super.child});

  final ValueNotifier<SettingsTvRow?> row;

  static ValueNotifier<SettingsTvRow?>? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SettingsTvAim>()?.row;

  @override
  bool updateShouldNotify(SettingsTvAim old) => old.row != row;
}

typedef SettingsTvRow = ({String title, String? about});

/// The words under a row: large enough for three metres on a TV, and on a
/// phone nearer to the name than to small print.
TextStyle? settingsHintStyle(BuildContext context) {
  final small = Theme.of(context).textTheme.labelSmall;
  final d = KDensity.of(context);
  return switch (d.formFactor) {
    FormFactor.desktop => small,
    FormFactor.phone => small?.copyWith(fontSize: d.type.caption),
    FormFactor.tv => small?.copyWith(fontSize: d.type.body - 1),
  };
}

/// The sentence of a page or a window under its title.
TextStyle? settingsLeadStyle(BuildContext context) {
  final d = KDensity.of(context);
  return Theme.of(context).textTheme.bodyLarge?.copyWith(
    color: KColors.textSecondary,
    fontSize: d.isPhone ? d.type.callout : null,
  );
}

/// The words of a whole section, never louder than its rows.
TextStyle? settingsAboutStyle(BuildContext context) {
  final d = KDensity.of(context);
  return Theme.of(context).textTheme.bodySmall
      ?.copyWith(fontSize: d.isTv ? d.type.body - 1 : null);
}

/// The answer of a row: quieter than its name, a step smaller on a phone.
TextStyle? settingsAnswerStyle(BuildContext context) {
  final d = KDensity.of(context);
  return Theme.of(context).textTheme.bodyMedium?.copyWith(
    color: KColors.textSecondary,
    fontSize: d.isPhone ? d.type.callout - 1 : null,
  );
}

/// A titled group of settings rows (DSN-054): the name stands over a matte
/// panel, the rows are parted by hairlines, and what has to be explained
/// about all of them is a quiet line under it. On a TV there is no panel:
/// the rows stand in the room, and the one under the remote is white.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.icon,
    this.rowIcons = false,
  });

  final String title;

  /// Said under the panel.
  final String? subtitle;

  /// The sign of the section where it stands alone, among sections of
  /// other pages; not drawn in the group itself.
  final IconData? icon;

  /// The rows are different things (sources, devices, accounts) and show
  /// their icons. Settings are told apart by their names.
  final bool rowIcons;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    // The page already says it: a section named like its group drops its
    // own title (DSN-029 review, «Воспроизведение» twice).
    final headless = SettingsPageTitle.of(context) == title;
    final inset = d.isTv ? 12.0 : 18.0;
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 22 : 28),
      child: FocusTraversalGroup(
        // BUG-338: every text its own node. Together they made one long
        // «heading» of the section, even of the page around it.
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!headless)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    0,
                    inset,
                    d.isTv ? 6 : 10,
                  ),
                  child: Semantics(
                    header: true,
                    child: Text(title, style: theme.textTheme.titleLarge),
                  ),
                ),
              if (children.isNotEmpty)
                SettingsRows(
                  icons: rowIcons,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  ),
                ),
              if (subtitle case final about?)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    d.isTv ? 4 : 10,
                    inset,
                    0,
                  ),
                  child: Text(about, style: settingsAboutStyle(context)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The panel of a group of rows (on a TV only their place in the room),
/// without a title.
class SettingsRows extends StatefulWidget {
  const SettingsRows({super.key, required this.child, this.icons = false});

  final bool icons;
  final Widget child;

  @override
  State<SettingsRows> createState() => _SettingsRowsState();
}

class _SettingsRowsState extends State<SettingsRows> {
  /// The column of the rows: the first row in it has no line over it.
  final _rows = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final rows = _SectionRows(
      rows: _rows,
      icons: widget.icons,
      child: KeyedSubtree(key: _rows, child: widget.child),
    );
    if (d.isTv) {
      // White is where the remote is, small buttons in a row included.
      return IconButtonTheme(
        data: IconButtonThemeData(
          style: ButtonStyle(
            backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.focused) ? KColors.focusFill : null,
            ),
            foregroundColor: WidgetStateProperty.resolveWith(
              (s) =>
                  s.contains(WidgetState.focused) ? KColors.focusLabel : null,
            ),
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          ),
        ),
        child: rows,
      );
    }
    return KPanel(
      padding: const EdgeInsets.all(6),
      borderRadius: BorderRadius.circular(d.panelRadius * .75),
      child: rows,
    );
  }
}

/// What a row knows about the section it stands in.
class _SectionRows extends InheritedWidget {
  const _SectionRows({
    required this.rows,
    required this.icons,
    required super.child,
  });

  final GlobalKey rows;
  final bool icons;

  static _SectionRows? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SectionRows>();

  @override
  bool updateShouldNotify(_SectionRows old) =>
      old.rows != rows || old.icons != icons;
}

/// The hairline over a row, from its words to the edge of the panel; the
/// first row of the panel has none. Rows come and go inside builders, so
/// only the place on the page says which one is first.
class _RowLine extends SingleChildRenderObjectWidget {
  const _RowLine({required this.rows, required this.indent, super.child});

  final GlobalKey rows;
  final double indent;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRowLine(rows, indent, KColors.stroke, Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, _RenderRowLine box) => box
    ..rows = rows
    ..indent = indent
    ..color = KColors.stroke
    ..direction = Directionality.of(context)
    ..markNeedsPaint();
}

class _RenderRowLine extends RenderProxyBox {
  _RenderRowLine(this.rows, this.indent, this.color, this.direction);

  GlobalKey rows;
  double indent;
  Color color;
  TextDirection direction;

  @override
  void paint(PaintingContext context, Offset offset) {
    final column = rows.currentContext?.findRenderObject();
    if (column is RenderBox && column.hasSize && size.height > 0) {
      final top = localToGlobal(Offset.zero, ancestor: column).dy;
      if (top > 1) {
        final ltr = direction == TextDirection.ltr;
        context.canvas.drawRect(
          Rect.fromLTRB(
            offset.dx + (ltr ? indent : 0),
            offset.dy - .25,
            offset.dx + size.width - (ltr ? 0 : indent),
            offset.dy + .25,
          ),
          Paint()..color = color,
        );
      }
    }
    super.paint(context, offset);
  }
}

/// Settings found by a search: a row that has nothing of [query] in it
/// stays out of the results (DSN-054).
class SettingsFound extends InheritedWidget {
  const SettingsFound({super.key, required this.query, required super.child});

  /// Lower case; null: the whole section was found, every row stays.
  final String? query;

  static String? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsFound>()?.query;

  /// Whether a row or a block with these [words] is among the results.
  static bool shows(BuildContext context, Iterable<String?> words) {
    final q = of(context);
    return q == null || words.any((w) => w?.toLowerCase().contains(q) ?? false);
  }

  @override
  bool updateShouldNotify(SettingsFound old) => old.query != query;
}

/// What stands between the rows of a section (a note, a button): out of the
/// way while single rows are searched, unless one of [words] was found.
class SettingsExtra extends StatelessWidget {
  const SettingsExtra({super.key, required this.child, this.words = const []});

  final List<String> words;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      SettingsFound.shows(context, words) ? child : const SizedBox.shrink();
}

/// Words on the page inside a section, in the column of the rows.
class SettingsNote extends StatelessWidget {
  const SettingsNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => SettingsExtra(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Text(text, style: settingsAboutStyle(context)),
    ),
  );
}

/// The title the settings page shows above its sections (a group); a
/// [SettingsSection] with the same title leaves its own out.
class SettingsPageTitle extends InheritedWidget {
  const SettingsPageTitle({
    super.key,
    required this.title,
    required super.child,
  });

  final String title;

  static String? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsPageTitle>()?.title;

  @override
  bool updateShouldNotify(SettingsPageTitle old) => old.title != title;
}

/// [SettingsTile.subtitleLines] of an explanation that is read to its end,
/// however large the text is (BUG-406).
const wholeSubtitle = 99;

/// The shapes of [SettingsTile]s that are being read.
class SettingsWaiting extends StatelessWidget {
  const SettingsWaiting({super.key, this.rows = 4, this.detailed = false});

  final int rows;

  /// The rows have a second line.
  final bool detailed;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return PaWaiting(
      label: context.l10n.commonLoading,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows; i++)
            Container(
              margin: d.isTv ? tvRowMargin : EdgeInsets.zero,
              constraints: BoxConstraints(
                minHeight: !d.isTv ? 46 : (detailed ? 52 : 44),
              ),
              padding: EdgeInsets.symmetric(
                horizontal: d.isTv ? 16 : 12,
                vertical: d.isTv ? 7 : 10,
              ),
              child: Row(
                children: [
                  const WaitingShape(width: 24, height: 24, radius: 7),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        WaitingLine(
                          width: 130.0 + i * 5 % 4 * 32,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        if (detailed)
                          WaitingLine(
                            width: 90.0 + i * 3 % 4 * 24,
                            style: settingsHintStyle(context),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A focusable row: a title, its present [value] at the end, a line of
/// explanation where a choice has a consequence, a trailing widget.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.subtitleLines = 1,
    this.value,
    this.also = const [],
    this.onTap,
    this.trailing,
    this.sign = Icons.chevron_right,
    this.selected,
    this.toggled,
    this.haptic = HapticEvent.tap,
    this.leading,
    this.autofocus = false,
    this.focusNode,
  });

  /// The row the remote starts at when the page opens.
  final bool autofocus;
  final FocusNode? focusNode;

  /// Drawn where rows are different things: outside a [SettingsSection] or
  /// in one with [SettingsSection.rowIcons].
  final IconData icon;

  /// Drawn instead of [icon] (an avatar in the list of profiles).
  final Widget? leading;
  final String title;
  final String? subtitle;
  final int subtitleLines;

  /// The answer of the row, at its end; under the title when there is no
  /// room beside it.
  final String? value;

  /// What the search finds this row by and is not written on it.
  final List<String> also;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// What stands at the end of a row that does something.
  final IconData sign;

  /// Radio-style tiles report their state to screen readers.
  final bool? selected;

  /// Switch-style tiles report on/off to screen readers.
  final bool? toggled;

  /// What a tap feels like (UI-062).
  final HapticEvent? haptic;

  @override
  Widget build(BuildContext context) {
    if (!SettingsFound.shows(context, [title, subtitle, value, ...also])) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final section = _SectionRows.of(context);
    final mark = leading != null || section == null || section.icons;
    final row = Semantics(
      // BUG-446, BUG-504: a row outside of a section (the switch
      // «Дополнительно») took the whole page for its own place.
      container: true,
      selected: selected,
      inMutuallyExclusiveGroup: selected != null,
      child: KFocusable(
        onActivate: onTap,
        autofocus: autofocus,
        focusNode: focusNode,
        onFocusChange: !d.isTv
            ? null
            : (f) {
                if (f) {
                  SettingsTvAim.maybeOf(context)?.value = (
                    title: title,
                    about: subtitle,
                  );
                }
              },
        // A row without its own action around its own buttons (a source
        // with Rescan and Remove) is no Tab stop itself (UI-021).
        focusable: onTap != null || trailing == null,
        focusScale: 1.0,
        light: false,
        shadow: false,
        frame: !d.isTv,
        radius: d.controlRadius,
        semanticLabel: title,
        toggled: toggled,
        haptic: haptic,
        builder: (context, focused) {
          // DSN-029: the remote's focus is the light plaque on TV; a pointer
          // or keyboard focus elsewhere is a soft highlight on the glass.
          // With buttons of its own the one under the remote is white, not
          // the row round it.
          final plaque =
              focused && d.isTv && (onTap != null || trailing == null);
          final ink = plaque ? KColors.focusLabel : null;
          final style = theme.textTheme.titleMedium?.copyWith(color: ink);
          final name = ExcludeSemantics(
            // Large text on a phone: a word is never cut in two.
            child: MediaQuery.textScalerOf(context).scale(10) > 13
                ? WholeWords(title, style: style)
                : Text(title, style: style),
          );
          return AnimatedContainer(
            duration: PaMotion.of(context).duration(KMotion.focus),
            margin: d.isTv ? tvRowMargin : EdgeInsets.zero,
            constraints: BoxConstraints(
              minHeight: !d.isTv ? 46 : (subtitle == null ? 44 : 52),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: d.isTv ? 16 : 12,
              vertical: d.isTv ? 7 : 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(
                d.isTv ? tvRowRadius : d.controlRadius,
              ),
              color: plaque
                  ? KColors.focusFill
                  : focused && onTap != null
                  ? KColors.overlay(.09)
                  : settingsRowColour(context),
            ),
            child: Row(
              children: [
                if (mark) ...[
                  leading ?? Icon(icon, color: ink ?? KColors.textSecondary),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (value == null)
                        name
                      else
                        // Side by side while both fit, else the answer is
                        // a line of its own.
                        OverflowBar(
                          alignment: MainAxisAlignment.spaceBetween,
                          spacing: 16,
                          overflowSpacing: 1,
                          children: [
                            name,
                            Text(
                              value!,
                              style: settingsAnswerStyle(context)
                                  ?.copyWith(color: ink),
                            ),
                          ],
                        ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: settingsHintStyle(context)
                              ?.copyWith(color: ink),
                          // A phone has no width to cut from: the words that
                          // matter stay (DSN-045); nor has half a TV.
                          maxLines: switch (d.formFactor) {
                            FormFactor.phone => math.max(subtitleLines, 4),
                            // Beside the rows it stands whole.
                            FormFactor.tv =>
                              SettingsTvAim.maybeOf(context) == null
                                  ? math.max(subtitleLines, 3)
                                  : 1,
                            FormFactor.desktop => subtitleLines,
                          },
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                // Words never touch the switch (DSN-054).
                const SizedBox(width: 12),
                if (trailing case final trailing?)
                  _OnPlaque(plaque: plaque, child: trailing)
                else if (onTap != null)
                  Icon(
                    sign,
                    size: sign == Icons.chevron_right ? null : 20,
                    color: ink ?? KColors.textTertiary,
                  ),
              ],
            ),
          );
        },
      ),
    );
    if (section == null || d.isTv) return row;
    return _RowLine(rows: section.rows, indent: mark ? 50 : 12, child: row);
  }
}

/// An on/off row; the whole row toggles.
class SettingsSwitchTile extends StatelessWidget {
  const SettingsSwitchTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.subtitleLines = 2,
    this.autofocus = false,
  });

  final IconData icon;

  /// Drawn instead of [icon] (the picture of who it is about).
  final Widget? leading;
  final String title;
  final String? subtitle;

  /// More where the text must be read to its end.
  final int subtitleLines;
  final bool autofocus;
  final bool value;
  final ValueChanged<bool> onChanged;

  /// UI-062: a firm click on, a lighter tick off; UI-065: the sound of a
  /// switch on TV.
  void _toggle(bool on) {
    Haptics.play(on ? HapticEvent.toggleOn : HapticEvent.toggleOff);
    UiSounds.play(on ? UiSound.toggleOn : UiSound.toggleOff);
    onChanged(on);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    icon: icon,
    leading: leading,
    title: title,
    subtitle: subtitle,
    subtitleLines: subtitleLines,
    autofocus: autofocus,
    onTap: () => _toggle(!value),
    trailing: ExcludeFocus(
      child: ExcludeSemantics(
        child: Builder(
          builder: (context) => KSwitch(
            value: value,
            onChanged: _toggle,
            onPlaque: _OnPlaque.of(context),
          ),
        ),
      ),
    ),
    toggled: value,
    haptic: null,
  );
}

/// Whether the row around is the light plaque of the remote's focus: what is
/// light on the glass cannot be seen on it.
class _OnPlaque extends InheritedWidget {
  const _OnPlaque({required this.plaque, required super.child});

  final bool plaque;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_OnPlaque>()?.plaque ?? false;

  @override
  bool updateShouldNotify(_OnPlaque old) => old.plaque != plaque;
}

/// A row with a line to slide along (a size, a place): the name, the value
/// said in words, the slider under them. Left and Right move it while the
/// focus is on it.
class SettingsSliderTile extends StatefulWidget {
  const SettingsSliderTile({
    super.key,
    required this.title,
    required this.value,
    required this.position,
    required this.steps,
    required this.say,
    required this.onChanged,
  });

  final String title;

  /// The value now, in words.
  final String value;

  /// The step it stands at, 0..[steps].
  final double position;
  final int steps;

  /// A step in words, for screen readers.
  final String Function(double step) say;
  final ValueChanged<double> onChanged;

  @override
  State<SettingsSliderTile> createState() => _SettingsSliderTileState();
}

class _SettingsSliderTileState extends State<SettingsSliderTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final d = KDensity.of(context);
    final section = _SectionRows.of(context);
    final plaque = _focused && d.isTv;
    final ink = plaque ? KColors.focusLabel : null;
    final row = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) => setState(() => _focused = f),
      child: AnimatedContainer(
        duration: PaMotion.of(context).duration(KMotion.focus),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(d.controlRadius),
          color: plaque ? KColors.focusFill : KColors.overlay(0),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExcludeSemantics(
              child: OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                spacing: 16,
                children: [
                  Text(
                    widget.title,
                    style: theme.titleMedium?.copyWith(color: ink),
                  ),
                  Text(
                    widget.value,
                    style: settingsAnswerStyle(context)?.copyWith(color: ink),
                  ),
                ],
              ),
            ),
            SliderTheme(
              data: SliderThemeData(
                trackHeight: 4,
                activeTrackColor: ink ?? KColors.textPrimary,
                thumbColor: ink ?? KColors.textPrimary,
                inactiveTrackColor: ink?.withValues(alpha: .2),
                overlayColor: (ink ?? KColors.textPrimary).withValues(
                  alpha: .16,
                ),
              ),
              child: KSlider(
                pill: true,
                value: widget.position.clamp(0, widget.steps).toDouble(),
                max: widget.steps.toDouble(),
                divisions: widget.steps,
                semanticLabel: widget.title,
                semanticFormatterCallback: widget.say,
                onChanged: widget.onChanged,
              ),
            ),
          ],
        ),
      ),
    );
    if (section == null || d.isTv) return row;
    return _RowLine(rows: section.rows, indent: 12, child: row);
  }
}

/// A row that shows the current choice at its end and opens the others out
/// of itself: a small glass menu with a tick at the chosen one (DSN-054).
/// Options get the keys `<key>-<index>` when the tile has a [ValueKey].
class SettingsChoiceTile<T> extends StatelessWidget {
  const SettingsChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.options,
    required this.label,
    required this.onChanged,
    this.hint,
    this.also = const [],
  });

  final IconData icon;
  final String title;

  /// Other words the search finds it by, besides the hint and the options.
  final List<String> also;

  /// Shown under the options in the menu.
  final String? hint;
  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  Future<void> _pick(BuildContext context) async {
    final k = key;
    final prefix = k is ValueKey<String> ? k.value : null;
    final box = context.findRenderObject();
    // The closing menu gives the focus back: a field left in edit above
    // would pull the page to itself, away from this row.
    final focused = FocusManager.instance.primaryFocus;
    if (focused?.context?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      focused!.unfocus();
    }
    final picked = await showLongPressMenu<(T,)>(
      context,
      label: title,
      // Out of the answer at the end of the row.
      anchor: box is RenderBox && box.hasSize
          ? _endOf(box, Directionality.of(context))
          : null,
      // The middle of a TV does not say which row opened it.
      sectionTitles: [title],
      sections: [
        [
          for (final (i, o) in options.indexed)
            LongPressMenuAction(
              value: (o,),
              key: ValueKey('${prefix ?? title}-$i'),
              icon: Icons.check_rounded,
              label: label(o),
              selected: o == value,
            ),
        ],
      ],
      footer: hint,
    );
    // A record: null is a valid option (T may be nullable).
    if (picked != null && picked.$1 != value) {
      Haptics.play(HapticEvent.selection);
      onChanged(picked.$1);
    }
  }

  static Rect _endOf(RenderBox box, TextDirection direction) {
    final row = box.localToGlobal(Offset.zero) & box.size;
    // The menu lies over the lower half of the row, as grown from it.
    final y = row.center.dy;
    return direction == TextDirection.ltr
        ? Rect.fromLTRB(row.right - 24, y, row.right, y + 2)
        : Rect.fromLTRB(row.left, y, row.left + 24, y + 2);
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    icon: icon,
    title: title,
    value: label(value),
    also: [?hint, for (final o in options) label(o), ...also],
    onTap: () => _pick(context),
    sign: Icons.unfold_more_rounded,
  );
}

/// A row for a web address: it opens in the browser. A TV may have none:
/// there, and where nothing opened it, the address is copied.
class SettingsLinkTile extends StatelessWidget {
  const SettingsLinkTile({
    super.key,
    required this.icon,
    required this.title,
    required this.url,
    this.subtitle,
    this.subtitleLines = 2,
    this.value,
  });

  final IconData icon;
  final String title;
  final String url;

  /// Shown instead of [url] under the title.
  final String? subtitle;
  final int subtitleLines;
  final String? value;

  @override
  Widget build(BuildContext context) {
    final tile = SettingsTile(
      icon: icon,
      title: title,
      subtitle: subtitle ?? url,
      subtitleLines: subtitleLines,
      value: value,
      onTap: () => _open(context),
      sign: KDensity.of(context).isTv
          ? Icons.copy_rounded
          : Icons.open_in_new_rounded,
    );
    return KDensity.of(context).isTv
        ? Tooltip(message: context.l10n.aboutCopyLink, child: tile)
        : tile;
  }

  Future<void> _open(BuildContext context) async {
    if (!KDensity.of(context).isTv && await openExternalLink(Uri.parse(url))) {
      return;
    }
    if (context.mounted) await copyLink(context, url);
  }
}

/// Copies [url] to the clipboard and says so.
Future<void> copyLink(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final copied = context.l10n.aboutLinkCopied;
  await Clipboard.setData(ClipboardData(text: url));
  Haptics.play(HapticEvent.success);
  messenger?.showSnackBar(SnackBar(content: Text(copied)));
}

/// Whether the rare rows of a Settings section are on screen (DSN-029,
/// ADR-0232): inside a group, when that group's «Дополнительно» is open;
/// in the search results, always — the search finds every setting. A
/// section with rare rows of its own (the own Trakt app) asks this instead
/// of the stored switch. Outside Settings: off.
class SettingsAdvancedScope extends InheritedWidget {
  const SettingsAdvancedScope({
    super.key,
    required this.open,
    required super.child,
  });

  final bool open;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SettingsAdvancedScope>()
          ?.open ??
      false;

  @override
  bool updateShouldNotify(SettingsAdvancedScope old) => open != old.open;
}
