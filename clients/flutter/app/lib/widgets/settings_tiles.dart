// SPDX-License-Identifier: MPL-2.0
//
// Building blocks of Settings and About (UI-016): a titled section panel and
// focusable rows that work with touch, mouse and the TV remote. Redesign v2
// (DSN-029): the panel is liquid glass (PaGlass, opaque on weak devices and
// with «Reduce transparency»), a focused row on TV is the light plaque.

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'dialog_option.dart';
import 'focusable.dart';
import 'k_overlays.dart';
import 'k_panel.dart';

/// A titled panel of settings rows.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.icon,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    // The page already says it: a section named like its group drops its
    // own title (DSN-029 review, «Воспроизведение» twice).
    final headless = SettingsPageTitle.of(context) == title;
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 18 : 24),
      child: FocusTraversalGroup(
        child: KPanel(
          padding: EdgeInsets.all(d.isTv ? 16 : 18),
          borderRadius: BorderRadius.circular(d.panelRadius * .75),
          // BUG-338: every text its own node. Together they made one long
          // «heading» of the section, even of the page around it.
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // A header with an icon puts the icon and the title in the
                // columns of the rows below it (SettingsTile: 12 + 24 + 14).
                if (!headless)
                  Semantics(
                    header: true,
                    child: Padding(
                      padding: EdgeInsets.only(left: icon != null ? 12 : 0),
                      child: Row(
                        children: [
                          if (icon != null) ...[
                            Icon(icon, size: 24, color: KColors.accentSoft),
                            const SizedBox(width: 14),
                          ],
                          Expanded(
                            child: Text(
                              title,
                              style: theme.textTheme.titleLarge,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (subtitle != null) ...[
                  if (!headless) const SizedBox(height: 2),
                  Padding(
                    padding: EdgeInsets.only(
                      left: !headless && icon != null ? 50 : 0,
                    ),
                    child: Text(subtitle!, style: theme.textTheme.bodySmall),
                  ),
                ],
                const SizedBox(height: 12),
                ...children,
              ],
            ),
          ),
        ),
      ),
    );
  }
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

/// A focusable row: icon, title, optional subtitle and trailing widget.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.subtitleLines = 1,
    this.onTap,
    this.trailing,
    this.selected,
    this.toggled,
    this.haptic = HapticEvent.tap,
    this.leading,
    this.autofocus = false,
  });

  final IconData icon;

  /// Takes the focus when the page opens (the first row on a TV).
  final bool autofocus;

  /// Drawn instead of [icon] (an avatar in the list of profiles).
  final Widget? leading;
  final String title;
  final String? subtitle;
  final int subtitleLines;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// Radio-style tiles report their state to screen readers.
  final bool? selected;

  /// Switch-style tiles report on/off to screen readers.
  final bool? toggled;

  /// What a tap feels like (UI-062).
  final HapticEvent? haptic;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: selected != null,
      child: KFocusable(
        onActivate: onTap,
        // A row without its own action around its own buttons (a source
        // with Rescan and Remove) is no Tab stop itself (UI-021).
        focusable: onTap != null || trailing == null,
        autofocus: autofocus,
        focusScale: 1.0,
        light: false,
        shadow: false,
        radius: d.controlRadius,
        semanticLabel: title,
        toggled: toggled,
        haptic: haptic,
        builder: (context, focused) {
          // DSN-029: the remote's focus is the light plaque on TV; a pointer
          // or keyboard focus elsewhere is a soft highlight on the glass.
          final plaque = focused && d.isTv;
          final ink = plaque ? KColors.focusLabel : null;
          return AnimatedContainer(
            duration: PaMotion.of(context).duration(KMotion.focus),
            padding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: d.isTv ? 12 : 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(d.controlRadius),
              color: plaque
                  ? KColors.focusFill
                  : focused
                  ? KColors.overlay(.09)
                  : KColors.overlay(0),
            ),
            child: Row(
              children: [
                leading ?? Icon(icon, color: ink ?? KColors.textSecondary),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: Text(
                          title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: ink,
                          ),
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: ink,
                          ),
                          // A phone has no width to cut from: the words that
                          // matter stay (DSN-045).
                          maxLines: KDensity.of(context).isPhone
                              ? math.max(subtitleLines, 4)
                              : subtitleLines,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (trailing case final trailing?)
                  _OnPlaque(plaque: plaque, child: trailing)
                else if (onTap != null)
                  Icon(Icons.chevron_right, color: ink ?? KColors.textTertiary),
              ],
            ),
          );
        },
      ),
    );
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
    this.subtitleLines = 2,
    this.autofocus = false,
  });

  final IconData icon;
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
    title: title,
    subtitle: subtitle,
    subtitleLines: subtitleLines,
    autofocus: autofocus,
    onTap: () => _toggle(!value),
    trailing: ExcludeFocus(
      child: ExcludeSemantics(
        child: _TileSwitch(value: value, onChanged: _toggle),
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

class _TileSwitch extends StatelessWidget {
  const _TileSwitch({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    if (_OnPlaque.of(context)) {
      // On is a dark track with a light thumb, off a dark outline and thumb.
      final (ink, fill) = (KColors.focusLabel, KColors.focusFill);
      return Switch.adaptive(
        value: value,
        onChanged: onChanged,
        thumbColor: WidgetStatePropertyAll(value ? fill : ink),
        trackOutlineColor: WidgetStatePropertyAll(ink),
        trackColor: WidgetStatePropertyAll(value ? ink : fill),
      );
    }
    return Switch.adaptive(
      value: value,
      onChanged: onChanged,
      // DSN-029 review: the off state stays readable on the glass
      // (WCAG 1.4.11): a lighter thumb and outline; on is the theme's.
      thumbColor: _offOnly(KColors.textSecondary),
      trackOutlineColor: _offOnly(KColors.textTertiary),
      trackColor: _offOnly(KColors.overlay(.06)),
    );
  }
}

/// [color] for a switch that is off and enabled; the theme otherwise.
WidgetStateProperty<Color?> _offOnly(Color color) =>
    WidgetStateProperty.resolveWith(
      (states) =>
          states.contains(WidgetState.selected) ||
              states.contains(WidgetState.disabled)
          ? null
          : color,
    );

/// A row that shows the current choice and opens a dialog to pick another.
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
  });

  final IconData icon;
  final String title;

  /// Shown under the options in the dialog.
  final String? hint;
  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  Future<void> _pick(BuildContext context) async {
    final k = key;
    final prefix = k is ValueKey<String> ? k.value : null;
    final picked = await showKDialog<(T,)>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final (i, o) in options.indexed)
            DialogOption(
              key: prefix == null ? null : ValueKey('$prefix-$i'),
              onPressed: () => Navigator.of(context).pop((o,)),
              child: Semantics(
                selected: o == value,
                inMutuallyExclusiveGroup: true,
                child: Row(
                  children: [
                    Icon(
                      o == value
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(label(o))),
                  ],
                ),
              ),
            ),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
              child: Text(hint!, style: Theme.of(context).textTheme.bodySmall),
            ),
        ],
      ),
    );
    // A record: null is a valid option (T may be nullable).
    if (picked != null && picked.$1 != value) {
      Haptics.play(HapticEvent.selection);
      onChanged(picked.$1);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTile(
    icon: icon,
    title: title,
    subtitle: label(value),
    subtitleLines: 2,
    onTap: () => _pick(context),
  );
}

/// A row for a web address. Activating it copies the address: the app has
/// no browser integration, and on a TV there may be no browser at all.
class SettingsLinkTile extends StatelessWidget {
  const SettingsLinkTile({
    super.key,
    required this.icon,
    required this.title,
    required this.url,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String url;

  /// Shown instead of [url] under the title.
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Tooltip(
      message: l.aboutCopyLink,
      child: SettingsTile(
        icon: icon,
        title: title,
        subtitle: subtitle ?? url,
        subtitleLines: 2,
        onTap: () => copyLink(context, url),
        trailing: Icon(Icons.copy_rounded, color: KColors.textTertiary),
      ),
    );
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
