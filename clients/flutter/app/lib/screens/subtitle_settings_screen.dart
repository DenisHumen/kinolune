// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaRoomField;

import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../subtitles/opensubtitles_section.dart';
import '../theme/kinolune_theme.dart';
import '../theme/room.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';

/// The frame under the sample: an open film of the demo library, with light
/// and dark places in it.
const _frame = AssetImage('assets/demo-films/cosmos-laundromat-backdrop.jpg');

/// Subtitle style (PLAY-007): the system caption style by default, or the
/// user's size, font, text color and background; the position always.
/// The sample over a real frame never leaves the screen and lights the
/// page (DSN-054): every change is seen where it will be, ready styles come
/// first, the details under them. PLAY-006: whether ASS
/// keeps its own styles, and how bright subtitles are over HDR video.
class SubtitleSettingsScreen extends StatefulWidget {
  const SubtitleSettingsScreen({super.key, this.captionStyleLoader});

  /// Reads the system caption style; default [SystemCaptionStyle.read].
  final Future<SystemCaptionStyle?> Function()? captionStyleLoader;

  @override
  State<SubtitleSettingsScreen> createState() => _SubtitleSettingsScreenState();
}

class _SubtitleSettingsScreenState extends State<SubtitleSettingsScreen>
    with WidgetsBindingObserver {
  SystemCaptionStyle? _system;
  bool _systemRead = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _readSystem();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the system caption settings.
    if (state == AppLifecycleState.resumed) _readSystem();
  }

  Future<void> _readSystem() async {
    final load = widget.captionStyleLoader ?? SystemCaptionStyle.read;
    SystemCaptionStyle? style;
    try {
      style = await load();
    } catch (_) {
      style = null;
    }
    if (mounted) {
      setState(() {
        _system = style;
        _systemRead = true;
      });
    }
  }

  /// What the system style means on this device now.
  String? _systemNote(AppLocalizations l) => !_systemRead
      ? null
      : _system == null
      ? l.subtitlesSystemStyleNone
      : _system!.enabled
      ? l.subtitlesSystemStyleOn
      : l.subtitlesSystemStyleDisabled;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return KRoomSource(
      art: _frame.assetName,
      peek: (aspect) => PaRoomField.peek(_frame.assetName, aspect, roomCeiling),
      load: (aspect) =>
          PaRoomField.load(_frame.assetName, _frame, aspect, roomCeiling),
      child: ValueListenableBuilder<SubtitleSettings>(
        valueListenable: services.subtitleSettings,
        builder: (context, s, _) => SettingsPage(
          scrollKey: const ValueKey('subtitles-page'),
          title: l.subtitlesStyleTitle,
          beside: _Preview(appearance: s.resolve(_system)),
          children: _rows(context, l, s, services.setSubtitleSettings),
        ),
      ),
    );
  }

  List<Widget> _rows(
    BuildContext context,
    AppLocalizations l,
    SubtitleSettings s,
    ValueChanged<SubtitleSettings> set,
  ) {
    final own = !s.useSystemStyle;
    return [
      _ReadyStyles(settings: s, system: _system, onPicked: set),
      if (!own)
        if (_systemNote(l) case final note?)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 20),
            child: Text(
              note,
              key: const ValueKey('subtitles-system-note'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      SettingsSection(
        title: l.subtitlesCustomise,
        children: [
          if (own) ...[
            SettingsSliderTile(
              key: const ValueKey('subtitles-size'),
              title: l.subtitlesSize,
              value: l.subtitlesPercent((s.scale * 100).round()),
              position: _nearest(SubtitleSettings.scales, s.scale).toDouble(),
              steps: SubtitleSettings.scales.length - 1,
              say: (v) => l.subtitlesPercent(
                (SubtitleSettings.scales[v.round()] * 100).round(),
              ),
              onChanged: (v) =>
                  set(s.copyWith(scale: SubtitleSettings.scales[v.round()])),
            ),
          ],
          SettingsSliderTile(
            key: const ValueKey('subtitles-position'),
            title: l.subtitlesPosition,
            value: l.subtitlesPositionValue((s.position * 100).round()),
            position:
                (s.position - SubtitleSettings.minPosition) /
                SubtitleSettings.positionStep,
            steps:
                ((SubtitleSettings.maxPosition - SubtitleSettings.minPosition) /
                        SubtitleSettings.positionStep)
                    .round(),
            say: (v) => l.subtitlesPositionValue(
              (v * SubtitleSettings.positionStep * 100).round(),
            ),
            onChanged: (v) => set(
              s.copyWith(
                position:
                    SubtitleSettings.minPosition +
                    v * SubtitleSettings.positionStep,
              ),
            ),
          ),
          if (own) ...[
            _Choice(
              title: l.subtitlesTextColor,
              value: _colorName(l, s.textColor),
              children: [
                for (final (i, c) in SubtitleSettings.textColors.indexed)
                  _Swatch(
                    key: ValueKey('subtitles-color-$i'),
                    color: c,
                    name: _colorName(l, c),
                    selected: c == s.textColor,
                    onTap: () => set(s.copyWith(textColor: c)),
                  ),
              ],
            ),
            _Choice(
              title: l.subtitlesFont,
              children: [
                for (final (i, f) in SubtitleFont.values.indexed)
                  _FontPill(
                    key: ValueKey('subtitles-font-$i'),
                    font: f,
                    name: _fontName(l, f),
                    selected: f == s.font,
                    onTap: () => set(s.copyWith(font: f)),
                  ),
              ],
            ),
            SettingsChoiceTile<SubtitleBackground>(
              key: const ValueKey('subtitles-background'),
              icon: Icons.rectangle_outlined,
              title: l.subtitlesBackground,
              value: s.background,
              options: SubtitleBackground.values,
              label: (b) => switch (b) {
                SubtitleBackground.none => l.subtitlesBackgroundNone,
                SubtitleBackground.translucent =>
                  l.subtitlesBackgroundTranslucent,
                SubtitleBackground.opaque => l.subtitlesBackgroundOpaque,
              },
              onChanged: (v) => set(s.copyWith(background: v)),
            ),
          ],
          SettingsChoiceTile<int>(
            key: const ValueKey('subtitles-hdr'),
            icon: Icons.hdr_on_outlined,
            title: l.subtitlesHdrBrightness,
            hint: l.subtitlesHdrBrightnessHint,
            value: s.hdrPeakNits,
            options: SubtitleRenderOptions.hdrPeakChoices,
            label: l.subtitlesHdrBrightnessValue,
            onChanged: (v) => set(s.copyWith(hdrPeakNits: v)),
          ),
          // PLAY-006: ASS keeps its own style unless overridden.
          SettingsSwitchTile(
            key: const ValueKey('subtitles-override-ass'),
            icon: Icons.format_paint_outlined,
            title: l.subtitlesOverrideAss,
            subtitle: s.overrideAssStyle
                ? l.subtitlesOverrideAssOn
                : l.subtitlesOverrideAssOff,
            value: s.overrideAssStyle,
            onChanged: (v) => set(s.copyWith(overrideAssStyle: v)),
          ),
        ],
      ),
      SettingsRows(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // PLAY-008: «Найти субтитры» in the player.
            SettingsTile(
              key: const ValueKey('subtitles-online'),
              icon: Icons.travel_explore_outlined,
              title: l.subtitlesOnlineTitle,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const OnlineSubtitlesScreen(),
                ),
              ),
            ),
            if (s != const SubtitleSettings())
              SettingsTile(
                key: const ValueKey('subtitles-reset'),
                icon: Icons.restart_alt,
                title: l.subtitlesReset,
                onTap: () => set(const SubtitleSettings()),
                trailing: const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    ];
  }

  static int _nearest(List<double> all, double v) {
    var best = 0;
    for (final (i, x) in all.indexed) {
      if ((x - v).abs() < (all[best] - v).abs()) best = i;
    }
    return best;
  }

  static String _fontName(AppLocalizations l, SubtitleFont f) => switch (f) {
    SubtitleFont.sansSerif => l.subtitlesFontSans,
    SubtitleFont.serif => l.subtitlesFontSerif,
    SubtitleFont.monospace => l.subtitlesFontMono,
    SubtitleFont.casual => l.subtitlesFontCasual,
    SubtitleFont.cursive => l.subtitlesFontCursive,
    SubtitleFont.condensed => l.subtitlesFontCondensed,
    SubtitleFont.smallCaps => l.subtitlesFontSmallCaps,
  };

  static String _colorName(AppLocalizations l, Color c) =>
      switch (c.toARGB32()) {
        0xFFFFFFFF => l.subtitlesColorWhite,
        0xFFFFFF00 => l.subtitlesColorYellow,
        0xFF00FFFF => l.subtitlesColorCyan,
        0xFF00FF00 => l.subtitlesColorGreen,
        0xFFFF00FF => l.subtitlesColorMagenta,
        _ => l.subtitlesColorBlack,
      };
}

/// The sample: the player's own subtitles over a frame of a film.
class _Preview extends StatelessWidget {
  const _Preview({required this.appearance});
  final SubtitleAppearance appearance;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    return Semantics(
      image: true,
      label: '${l.subtitlesPreviewLine1} ${l.subtitlesPreviewLine2}',
      excludeSemantics: true,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          // Over the rows (a phone, a narrow window) it leaves them room.
          constraints: BoxConstraints(
            maxWidth:
                MediaQuery.sizeOf(context).width < SettingsPage.besideFrom &&
                    !d.isTv
                ? MediaQuery.sizeOf(context).height * .34 * 16 / 9
                : double.infinity,
          ),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(d.panelRadius * .75),
              child: Stack(
                key: const ValueKey('subtitles-preview'),
                fit: StackFit.expand,
                children: [
                  const Image(image: _frame, fit: BoxFit.cover),
                  SubtitleOverlay(
                    lines: [l.subtitlesPreviewLine1, l.subtitlesPreviewLine2],
                    appearance: appearance,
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

/// Whole looks to pick from: as on this device, white, warm yellow, on a
/// plate, large. Each is drawn as it is on a piece of the same frame. One
/// changes only what a look is made of; the place and the rest stay.
class _ReadyStyles extends StatelessWidget {
  const _ReadyStyles({
    required this.settings,
    required this.system,
    required this.onPicked,
  });

  final SubtitleSettings settings;
  final SystemCaptionStyle? system;
  final ValueChanged<SubtitleSettings> onPicked;

  static SubtitleSettings _own(
    SubtitleSettings s, {
    Color text = const Color(0xFFFFFFFF),
    SubtitleBackground background = SubtitleBackground.none,
    double scale = 1,
  }) => s.copyWith(
    useSystemStyle: false,
    font: SubtitleFont.sansSerif,
    textColor: text,
    background: background,
    scale: scale,
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final s = settings;
    final looks = [
      (l.subtitlesLookSystem, s.copyWith(useSystemStyle: true)),
      (l.subtitlesLookClassic, _own(s)),
      (l.subtitlesLookCinema, _own(s, text: SubtitleSettings.textColors[1])),
      (
        l.subtitlesLookPlate,
        _own(s, background: SubtitleBackground.translucent),
      ),
      (l.subtitlesLookLarge, _own(s, scale: 1.5)),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: FocusTraversalGroup(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, (name, look)) in looks.indexed)
                Padding(
                  padding: EdgeInsets.only(left: i == 0 ? 0 : 12),
                  child: _Look(
                    key: ValueKey('subtitles-look-$i'),
                    name: name,
                    appearance: look.resolve(system),
                    // The look of the system is the system's whatever the
                    // own values under it are.
                    selected: i == 0
                        ? s.useSystemStyle
                        : !s.useSystemStyle && look == s,
                    // Wider for large words; they are not cut.
                    width:
                        (d.isTv ? 92 : 108) *
                        (MediaQuery.textScalerOf(context).scale(10) / 10).clamp(
                          1,
                          1.7,
                        ),
                    onTap: () => onPicked(look),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Look extends StatelessWidget {
  const _Look({
    super.key,
    required this.name,
    required this.appearance,
    required this.selected,
    required this.width,
    required this.onTap,
  });

  final String name;
  final SubtitleAppearance appearance;
  final bool selected;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final (family, features) = SubtitleOverlay.family(appearance.font);
    final edge = appearance.edge == SubtitleEdge.outline;
    TextStyle sample({Paint? stroke}) => TextStyle(
      fontSize: 19 * appearance.fontScale.clamp(.6, 1.5),
      height: 1.2,
      fontWeight: FontWeight.w600,
      fontFamily: family,
      fontFeatures: features,
      color: stroke == null ? appearance.textColor : null,
      foreground: stroke,
    );
    return SizedBox(
      width: width,
      child: Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: KFocusable(
          onActivate: onTap,
          semanticLabel: name,
          radius: d.controlRadius,
          focusScale: d.focusScaleButton,
          light: false,
          shadow: false,
          builder: (context, focused) => ExcludeSemantics(
            child: Column(
              children: [
                AnimatedContainer(
                  duration: KMotion.focus,
                  height: width * .62,
                  foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(d.controlRadius),
                    border: Border.all(
                      color: selected
                          ? KColors.textPrimary.withValues(alpha: .8)
                          : KColors.overlay(.1),
                      width: selected ? 1.5 : 1,
                    ),
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(d.controlRadius),
                    image: const DecorationImage(
                      image: _frame,
                      fit: BoxFit.cover,
                      alignment: Alignment(.3, .8),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: MediaQuery.withNoTextScaling(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      color: appearance.backgroundColor,
                      child: Stack(
                        children: [
                          if (edge)
                            Text(
                              'Aa', // l10n-ignore: a sample of the letters
                              style: sample(
                                stroke: Paint()
                                  ..style = PaintingStyle.stroke
                                  ..strokeWidth = 3
                                  ..color = const Color(0xFF000000),
                              ),
                            ),
                          Text(
                            'Aa', // l10n-ignore: a sample of the letters
                            style: sample(),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 7),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                  child: Text(
                    name,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: selected || focused
                          ? KColors.textPrimary
                          : KColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row with its choices under the name.
class _Choice extends StatelessWidget {
  const _Choice({required this.title, required this.children, this.value});

  final String title;
  final String? value;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: theme.titleMedium)),
              if (value case final v?)
                ExcludeSemantics(
                  child: Text(
                    v,
                    style: theme.bodyMedium?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          FocusTraversalGroup(
            child: Wrap(spacing: 8, runSpacing: 8, children: children),
          ),
        ],
      ),
    );
  }
}

/// A colour as a disc; its name is for screen readers and at the end of the
/// row once chosen.
class _Swatch extends StatelessWidget {
  const _Swatch({
    super.key,
    required this.color,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    inMutuallyExclusiveGroup: true,
    child: KFocusable(
      onActivate: onTap,
      semanticLabel: name,
      radius: 99,
      light: false,
      shadow: false,
      focusScale: 1,
      // As large as a finger; the disc inside it is smaller.
      builder: (context, _) => SizedBox.square(
        dimension: 44,
        child: Center(
          child: AnimatedContainer(
            duration: KMotion.focus,
            width: selected ? 38 : 30,
            height: selected ? 38 : 30,
            padding: EdgeInsets.all(selected ? 4 : 0),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: selected
                  ? Border.all(color: KColors.textPrimary, width: 1.5)
                  : null,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                // The black one is seen by its line.
                border: Border.all(color: KColors.overlay(.34)),
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The name of a font in the font itself.
class _FontPill extends StatelessWidget {
  const _FontPill({
    super.key,
    required this.font,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final SubtitleFont font;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final (family, features) = SubtitleOverlay.family(font);
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: KFocusable(
        onActivate: onTap,
        semanticLabel: name,
        radius: 999,
        light: false,
        focusScale: d.focusScaleButton,
        builder: (context, focused) => GlassPillSurface(
          focused: focused,
          selected: selected,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: ExcludeSemantics(
            child: Text(
              name,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontFamily: family,
                fontFamilyFallback: family == null
                    ? null
                    : const ['sans-serif', ...kFontFallback],
                fontFeatures: features,
                fontWeight: FontWeight.w500,
                color: GlassPillSurface.foreground(
                  focused: focused,
                  selected: selected,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
