// SPDX-License-Identifier: MPL-2.0
//
// The whole visual language of the app lives in this one file. Values come
// from the generated design tokens in `design/flutter/pa_design` (DSN-002:
// PaColorScheme, PaTokens, PaDensity, Inter font); this file only adapts them
// to Flutter's ThemeData and to the form factors of the app.

import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoIcons, CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_player/pa_player.dart' as player show PaTokens;

import '../platform/form_factor.dart';
import '../tv_mode/tv_light_controller.dart' show TvLightPage;
import 'backdrop.dart';

/// UI-021: the alpha of [KColors.textTertiary] (47 %) instead of the design
/// token's 38 %, which had 3.5:1 on the dark backgrounds; 47 % has at least
/// 4.68:1 (WCAG AA for small text). The light token (45 %) is raised the
/// same way. Moving it into `design/tokens` is the design system's call.
const _tertiaryAlpha = 0x78 / 0xFF;

/// Colour roles used by the screens (01 §4.5), all taken from the generated
/// design tokens (`PaPalette`, `PaColorScheme`, DSN-003). Widgets use these
/// roles and never colour literals (test/literal_colors_test.dart); a new
/// palette or theme is a change of the scheme, not of the widgets
/// (docs/design/palette-v2.md, «Требование 1»).
///
/// Since the redesign v2 (DSN-030) the roles come from the [palette], by
/// default «Оникс» (`design/tokens/palettes/onyx`, owner 2026-12-18):
/// its dark variant by default (UI-003), the light variant derived from the
/// same base colours after [use] with [Brightness.light]. The app picks
/// them once, before it builds `MaterialApp` with [buildKinoluneTheme] for
/// the same brightness. Another palette is one line: [palette].
abstract final class KColors {
  /// The default palette of the app (redesign v2, DSN-030).
  static const defaultPalette = PaPalette.onyx;

  static PaPalette _palette = defaultPalette;
  static PaColorScheme _c = defaultPalette.dark;
  static Brightness _brightness = Brightness.dark;

  /// The active palette.
  static PaPalette get palette => _palette;

  /// Makes [p] the active palette (keeps the brightness). Widgets read the
  /// roles while they build, so call it before (re)building the app.
  static set palette(PaPalette p) {
    _palette = p;
    _c = schemeFor(_brightness);
    // The player (always dark) draws with the same palette.
    player.PaTokens.palette = p;
  }

  /// The active token scheme.
  static PaColorScheme get scheme => _c;

  /// Glass tokens of the active scheme (PaGlassSettings above the screens).
  static PaGlassScheme get glass => _palette.glass(_brightness);

  /// Whether the active scheme is the dark or the light one.
  static Brightness get brightness => _brightness;

  /// Makes the scheme for [brightness] active. Widgets read the roles while
  /// they build, so call it before (re)building the app.
  static void use(Brightness brightness) {
    _brightness = brightness;
    _c = schemeFor(brightness);
  }

  /// The token scheme for [brightness] in the active palette.
  static PaColorScheme schemeFor(Brightness brightness) =>
      _palette.scheme(brightness);

  static Color get bgBase => _c.bgBase;
  static Color get bgElevated => _c.bgElevated;
  static Color get bgElevated2 => _c.bgElevated2;
  static Color get stroke => _c.borderSubtle;
  static Color get textPrimary => _c.textPrimary;
  static Color get textSecondary => _c.textSecondary;
  static Color get textTertiary => tertiaryOf(_c);

  /// Muted text in small sizes (captions, hints, metadata ≤ 13 px): the
  /// palette's muted colour almost half way to the text colour. At
  /// these sizes anti-aliasing thins the glyphs, so the muted colour alone
  /// falls under WCAG AA on raised surfaces (a11y_test); larger muted text
  /// keeps [textSecondary].
  static Color get textCaption => captionOf(_c);

  /// [textCaption] of [c].
  static Color captionOf(PaColorScheme c) =>
      Color.lerp(c.textSecondary, c.textPrimary, .45)!;

  /// [textSecondary] as an opaque colour over [bgBase], for text drawn over
  /// artwork (UI-021): a translucent grey takes on the picture's colours.
  static Color get textSecondaryOnArt =>
      Color.alphaBlend(_c.textSecondary, _c.bgBase);

  /// The palette accent (play buttons, progress, focus ring).
  static Color get accent => _c.accentDefault;

  /// The accent while pressed.
  static Color get accentPressed => _c.accentPressed;

  /// The second accent (palette-v2 `accent2`: badges, links, the crescent).
  static Color get accentSoft => _c.textLink;
  static const live = PaTokens.accentLive;

  /// Text, icons and marks drawn straight over artwork or video (the
  /// title badge of a card, its progress bar): white in both themes.
  static const onArt = PaTokens.textOnScrim;

  /// Text on the accent fill (light or dark, by contrast).
  static Color get onAccent => _c.textOnAccent;

  /// Darkest backdrop (behind video, under shadows of text over artwork).
  static Color get sunken => _c.bgSunken;

  /// The body of dark glass (the lens of the main button): the deepest tone
  /// of the dark scheme in both themes, so its light reads.
  static Color get lens => _palette.dark.bgSunken;

  /// TV focused button: white fill, dark label (01 §4.5 focus/*).
  static Color get focusFill => _c.focusFill;
  static Color get focusLabel => _c.focusLabel;

  /// [statusProblem] as the ink of the white plate of the focus (DSN-054):
  /// the same red, as dark as 5:1 on the plate needs, so that what takes
  /// something away for good stays red when it is chosen.
  static Color get focusProblem {
    final plate = focusFill.computeLuminance();
    var red = HSLColor.fromColor(statusProblem);
    double contrast(double a, double b) =>
        a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
    while (red.lightness > .02 &&
        contrast(red.toColor().computeLuminance(), plate) < 5) {
      red = red.withLightness(red.lightness - .02);
    }
    return red.toColor();
  }

  static Color get focusGlow => _c.focusRing.withValues(alpha: .45);

  /// TV focus ring (`focus.ring`, BUG-063): forms and sheets on TV.
  static Color get focusRing => _c.focusRing;

  /// Hover fill of a tile (`bg.hover`).
  static Color get hover => _c.bgHover;

  static const scrimStrong = PaTokens.scrimBottomStrong;

  /// Green, yellow and red of statuses (UI-044 «Всё ли в порядке»).
  static Color get statusOk => _c.statusSuccess;
  static Color get statusWarning => _c.statusWarning;
  static Color get statusProblem => _c.statusDanger;

  /// [PaColorScheme.textPrimary] at [alpha]: the neutral overlay of the
  /// scheme (white in the dark theme, black in the light one) for fills
  /// such as input fields, chips and scrollbars.
  static Color overlay(double alpha) => _c.textPrimary.withValues(alpha: alpha);

  /// The tertiary text colour of [c] (see [_tertiaryAlpha]). Palettes
  /// derive an opaque tertiary that already has ≥ 4.3:1; it is used as is.
  static Color tertiaryOf(PaColorScheme c) => c.textTertiary.a >= 1
      ? c.textTertiary
      : c.textPrimary.withValues(
          alpha: c.textTertiary.a > _tertiaryAlpha
              ? c.textTertiary.a
              : _tertiaryAlpha,
        );
}

/// Motion tokens (01 §4.7).
abstract final class KMotion {
  static const focus = PaTokens.motionFocusOutDuration;
  static const focusOut = Duration(milliseconds: 150);
  static final press = PaTokens.motionPress.duration;
  static final page = PaTokens.motionPage.duration;
  static final crossfadeArt = PaTokens.motionCrossfadeArt.duration;
  static const focusCurve = Curves.easeOutBack;
  static final pageCurve = PaTokens.motionPage.curve;
}

/// Size/density per form factor from `PaDensity`. Android TV reports about
/// 960x540 logical pixels, while TV tokens are in 1920x1080 points, so TV
/// values are scaled by 1/2.
@immutable
class KDensity {
  const KDensity({
    required this.formFactor,
    required this.pageInsets,
    required this.gap,
    required this.rowGap,
    required this.posterWidth,
    required this.landscapeWidth,
    required this.albumWidth,
    required this.cardRadius,
    required this.panelRadius,
    required this.controlRadius,
    required this.focusScalePoster,
    required this.focusScaleCard,
    required this.focusScaleButton,
    required this.type,
    this.foldGutter,
  });

  factory KDensity._from(FormFactor f, PaDensity p, double k) {
    double s(TextStyle t) => t.fontSize! * k;
    final tv = f == FormFactor.tv;
    final touch = f == FormFactor.phone;
    // DSN-053: beside the large titles the 11 and 10 of macOS lists are lost
    // on a computer: captions and facts are a step larger here.
    final small = f == FormFactor.desktop ? 1.0 : 0.0;
    return KDensity(
      formFactor: f,
      pageInsets: EdgeInsets.fromLTRB(
        p.layoutMargin * k,
        tv ? 16 : (touch ? 12 : 24),
        p.layoutMargin * k,
        tv ? p.layoutSafeBottom * k : 24,
      ),
      gap: p.layoutGutter * k,
      rowGap: p.layoutSectionGap * k,
      posterWidth: touch ? 112 : p.layoutPosterWidth * k,
      landscapeWidth: p.layoutCardWidth * k,
      albumWidth: (p.layoutPosterWidth * k * 1.05).roundToDouble(),
      cardRadius: p.cardRadius * k,
      panelRadius: p.shapePanel * k,
      controlRadius: p.cardRadius * k,
      // Redesign v2 (DSN-030, palette-v2 «Поведение карточек»): a card
      // lifts ×1.06–1.10 under the pointer as under the remote's focus.
      focusScalePoster: touch ? 1 : PaTokens.posterFocusScale,
      focusScaleCard: touch ? 1 : PaTokens.cardHoverScale,
      focusScaleButton: touch ? 1 : PaTokens.buttonFocusScale,
      type: KType(
        display: s(p.typeDisplay),
        title1: s(p.typeTitle1),
        title2: s(p.typeTitle2),
        headline: s(p.typeHeadline),
        body: s(p.typeBody),
        callout: s(p.typeCallout),
        caption: s(p.typeCaption) + small,
        caption2: s(p.typeCaption2) + small,
      ),
    );
  }

  final FormFactor formFactor;
  final EdgeInsets pageInsets;
  final double gap;
  final double rowGap;
  final double posterWidth;
  final double landscapeWidth;
  final double albumWidth;

  /// Corner radius of a card (art of posters, tiles).
  final double cardRadius;

  /// Corner radius of a panel (dialogs, sheets, glass chrome).
  final double panelRadius;

  /// Corner radius of a control (fields, list tiles, menus).
  final double controlRadius;
  final double focusScalePoster;
  final double focusScaleCard;
  final double focusScaleButton;
  final KType type;

  /// UI-080: the width of the strip in the middle of the page that covers the
  /// fold of a half-open iPhone Duo held as a book; null everywhere else. Grids
  /// keep their gap over it.
  final double? foldGutter;

  /// The left and right [pageInsets] alone.
  EdgeInsets get pageSides =>
      EdgeInsets.only(left: pageInsets.left, right: pageInsets.right);

  bool get isTv => formFactor == FormFactor.tv;
  bool get isPhone => formFactor == FormFactor.phone;

  /// A phone in the hand, not a tablet ([isPhone] is every touch layout):
  /// its pages save height (UI-072).
  bool isCompact(BuildContext context) =>
      isPhone && MediaQuery.sizeOf(context).shortestSide < 600;
  bool get isDesktop => formFactor == FormFactor.desktop;

  /// Top padding of a shell page: [pageInsets] plus the system inset above
  /// the page (status bar and display cutout when Android draws edge to
  /// edge, the notch on iOS). Inside a [SafeArea] and on desktop and TV the
  /// system inset is zero, so only [pageInsets] remains. Page headers and
  /// heroes use this instead of `pageInsets.top`; backdrops still bleed
  /// under the status bar.
  double safeTop(BuildContext context) =>
      pageInsets.top + MediaQuery.paddingOf(context).top;

  /// Bottom padding of a page (DSN-043): [pageInsets] plus what floats over
  /// its end — the phone's glass tab bar, the home indicator — so the last
  /// element scrolls clear of it. Pages use this, not `pageInsets.bottom`.
  double bottomOf(BuildContext context) =>
      pageInsets.bottom + MediaQuery.paddingOf(context).bottom;

  /// UI-080: on a touch layout [pageInsets] take in the system insets at the
  /// sides (the camera and the status bar of an iPhone Duo, the notch of a
  /// phone on its side), so a page never puts its text under them while its
  /// pictures still run to the edge. Inside a [SafeArea] they are zero.
  static KDensity of(BuildContext context) {
    final d = forFactor(FormFactorScope.of(context));
    if (!d.isPhone) return d;
    final side = MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    final fold = PaFold.of(context);
    final gutter = fold == null || fold.horizontal
        ? null
        : _gutter(fold.bounds, fold.window.width);
    if (side.left == 0 && side.right == 0 && gutter == null) return d;
    return d._within(side, gutter);
  }

  /// A strip around the middle of the page that covers the whole [fold], also
  /// when it lies a little aside; null when it lies far from the middle.
  static double? _gutter(Rect fold, double width) {
    final middle = width / 2;
    final half = math.max(middle - fold.left, fold.right - middle);
    return half > width / 6 ? null : half * 2;
  }

  KDensity _within(EdgeInsets side, double? gutter) {
    // With a fold down the middle both sides are equal: the middle of the page
    // is the middle of the screen.
    final both = math.max(side.left, side.right);
    return KDensity(
      formFactor: formFactor,
      pageInsets: pageInsets.copyWith(
        left: pageInsets.left + (gutter == null ? side.left : both),
        right: pageInsets.right + (gutter == null ? side.right : both),
      ),
      gap: gap,
      rowGap: rowGap,
      posterWidth: posterWidth,
      landscapeWidth: landscapeWidth,
      albumWidth: albumWidth,
      cardRadius: cardRadius,
      panelRadius: panelRadius,
      controlRadius: controlRadius,
      focusScalePoster: focusScalePoster,
      focusScaleCard: focusScaleCard,
      focusScaleButton: focusScaleButton,
      type: type,
      foldGutter: gutter,
    );
  }

  static KDensity forFactor(FormFactor f) => switch (f) {
    FormFactor.tv => tv,
    FormFactor.phone => phone,
    FormFactor.desktop => desktop,
  };

  static final desktop = KDensity._from(
    FormFactor.desktop,
    PaDensity.desktop,
    1,
  );
  static final phone = KDensity._from(FormFactor.phone, PaDensity.phone, 1);
  static final tv = KDensity._from(FormFactor.tv, PaDensity.tv, .5);
}

@immutable
class KType {
  const KType({
    required this.display,
    required this.title1,
    required this.title2,
    required this.headline,
    required this.body,
    required this.callout,
    required this.caption,
    required this.caption2,
  });
  final double display,
      title1,
      title2,
      headline,
      body,
      callout,
      caption,
      caption2;
}

/// Inter Variable (OFL-1.1) bundled by `pa_design`; system fonts as fallback.
const kFontFamily = 'packages/pa_design/Inter';
const kFontFallback = <String>[
  'Roboto',
  'Noto Sans',
  'Cantarell',
  'DejaVu Sans',
];

/// The app theme for [formFactor] in the dark (default) or light scheme.
/// Every colour comes from the token scheme for [brightness]; the widgets
/// follow the same scheme through [KColors] once [KColors.use] is called
/// with this [brightness].
ThemeData buildKinoluneTheme(
  FormFactor formFactor, {
  Brightness brightness = Brightness.dark,
}) {
  final d = KDensity.forFactor(formFactor);
  final t = d.type;
  final c = KColors.schemeFor(brightness);
  final tertiary = KColors.tertiaryOf(c);
  final caption = KColors.captionOf(c);
  Color overlay(double alpha) => c.textPrimary.withValues(alpha: alpha);
  // DSN-030 polish: windows over a screen (dialogs, sheets, menus, snack
  // bars) are glass. Material cannot blur behind them, so the theme gives
  // them the opaque fallback of the glass with its rim; showKDialog and
  // showKSheet (widgets/k_overlays.dart) add the blur.
  final glass = KColors.palette.glass(brightness);
  final rim = BorderSide(color: glass.thick.highlight);
  final wide = formFactor != FormFactor.phone;
  // The roles not set here keep Material's defaults for the brightness.
  final base = brightness == Brightness.dark
      ? const ColorScheme.dark()
      : const ColorScheme.light();
  final scheme = base.copyWith(
    primary: KColors.accent,
    onPrimary: KColors.onAccent,
    // BUG-181: these resolve to Material's own lilac and teal otherwise
    // (copyWith copies the resolved value, not «same as primary»).
    primaryContainer: KColors.accent,
    onPrimaryContainer: KColors.onAccent,
    secondary: c.textLink,
    secondaryContainer: c.bgElevated2,
    onSecondaryContainer: c.textPrimary,
    surfaceTint: Colors.transparent,
    surface: c.bgBase,
    surfaceContainerLowest: c.bgBase,
    surfaceContainerLow: c.bgElevated,
    surfaceContainer: c.bgElevated,
    surfaceContainerHigh: c.bgElevated2,
    surfaceContainerHighest: c.bgElevated2,
    onSurface: c.textPrimary,
    onSurfaceVariant: c.textSecondary,
    outline: c.borderSubtle,
    outlineVariant: c.borderSubtle,
    error: KColors.live,
  );
  // UI-061: with the family, so the component themes below (app bar and
  // dialog titles, chips, fields) are in Inter too, not the system font.
  // UI-073: the app speaks the system's own typeface on Apple platforms (as
  // the engine names it: text cuts under 20 pt, display cuts above).
  final ios =
      formFactor == FormFactor.phone &&
      defaultTargetPlatform == TargetPlatform.iOS;
  final apple = ios || defaultTargetPlatform == TargetPlatform.macOS;
  final family = apple ? 'CupertinoSystemText' : kFontFamily;
  // BUG-193: the player speaks the same typeface.
  player.PaTokens.fontFamily = family;
  player.PaTokens.fontFamilyFallback = kFontFallback;
  TextStyle s(double size, FontWeight w, {double? height, Color? color}) =>
      TextStyle(
        fontFamily: apple && size >= 20 ? 'CupertinoSystemDisplay' : family,
        fontFamilyFallback: kFontFallback,
        fontSize: size,
        fontWeight: w,
        height: height,
        color: color ?? c.textPrimary,
        letterSpacing: 0,
      );
  // Redesign v2 (DSN-030): calmer and larger titles — a step bigger, one
  // weight lighter and slightly tighter, so headings read as a quiet
  // hierarchy over the artwork instead of shouting.
  TextStyle title(double size, {double height = 1.2}) => s(
    size,
    // UI-073: titles are bold, like large titles on Apple platforms.
    FontWeight.w700,
    height: height,
  ).copyWith(letterSpacing: -size * .012);
  final textTheme = TextTheme(
    displayLarge: title(t.display * 1.06, height: 1.1),
    displayMedium: title(t.display * .9, height: 1.12),
    headlineLarge: title(t.title1 * 1.1, height: 1.15),
    headlineMedium: title(t.title2 * 1.06, height: 1.2),
    headlineSmall: title(t.title2 * .95, height: 1.22),
    titleLarge: title(t.headline * 1.06, height: 1.28),
    titleMedium: s(t.callout, FontWeight.w600, height: 1.3),
    titleSmall: s(t.caption, FontWeight.w600, height: 1.3),
    bodyLarge: s(t.body + 1, FontWeight.w400, height: 1.45),
    bodyMedium: s(t.body, FontWeight.w400, height: 1.45),
    bodySmall: s(t.caption, FontWeight.w400, height: 1.35, color: caption),
    labelLarge: s(t.callout, FontWeight.w600),
    labelMedium: s(t.caption, FontWeight.w500, color: caption),
    labelSmall: s(t.caption2, FontWeight.w500, color: caption),
  );

  return ThemeData(
    // DSN-046: switches, text fields and bars of an Android phone or tablet
    // look as on an iPhone; what the system draws itself stays Android's.
    platform:
        formFactor == FormFactor.phone &&
            defaultTargetPlatform == TargetPlatform.android
        ? TargetPlatform.iOS
        : null,
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    // DSN-030: every page route draws the palette background with its
    // ambient light under the page (KBackdrop in KPageTransitionsBuilder).
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: c.bgBase,
    fontFamily: family,
    fontFamilyFallback: kFontFallback,
    textTheme: textTheme,
    visualDensity: VisualDensity.standard,
    splashFactory: formFactor == FormFactor.tv || apple
        ? NoSplash.splashFactory
        : InkSparkle.splashFactory,
    focusColor: overlay(.12),
    hoverColor: overlay(.06),
    dividerTheme: DividerThemeData(
      color: c.borderSubtle,
      thickness: 1,
      space: 1,
    ),
    // DSN-046: the touch layout has the iOS chevron everywhere.
    actionIconTheme: formFactor == FormFactor.phone
        ? ActionIconThemeData(
            backButtonIconBuilder: (_) => const Icon(CupertinoIcons.back),
          )
        : null,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: textTheme.titleLarge,
    ),
    cardTheme: CardThemeData(
      color: c.bgElevated,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(d.cardRadius),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: glass.thick.fallback,
      surfaceTintColor: Colors.transparent,
      shadowColor: glass.thick.shadowColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(d.panelRadius),
        side: rim,
      ),
      titleTextStyle: textTheme.headlineSmall,
      barrierColor: c.bgSunken.withValues(alpha: .55),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: glass.thick.fallback,
      modalBackgroundColor: glass.thick.fallback,
      surfaceTintColor: Colors.transparent,
      shadowColor: glass.thick.shadowColor,
      showDragHandle: true,
      dragHandleColor: overlay(.32),
      modalBarrierColor: c.bgSunken.withValues(alpha: .45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(d.panelRadius),
        ),
      ),
      constraints: const BoxConstraints(maxWidth: 640),
    ),
    // DSN-054: a plate of the app, not the light one of Material.
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: glass.thick.fallback,
        borderRadius: BorderRadius.circular(10),
        border: Border.fromBorderSide(rim),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      textStyle: textTheme.bodySmall?.copyWith(
        color: c.textPrimary,
        fontFamily: family,
        fontFamilyFallback: kFontFallback,
      ),
    ),
    // The material of the card menu (UI-063): glass, the preview radius.
    popupMenuTheme: PopupMenuThemeData(
      color: glass.regular.fallback,
      surfaceTintColor: Colors.transparent,
      shadowColor: glass.regular.shadowColor,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PaTokens.cardPreviewRadius * .66),
        side: BorderSide(color: glass.regular.highlight),
      ),
      textStyle: textTheme.bodyMedium,
      labelTextStyle: WidgetStatePropertyAll(textTheme.bodyMedium),
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(glass.regular.fallback),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(glass.regular.shadowColor),
        elevation: const WidgetStatePropertyAll(8),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              PaTokens.cardPreviewRadius * .66,
            ),
            side: BorderSide(color: glass.regular.highlight),
          ),
        ),
      ),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      menuStyle: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(glass.regular.fallback),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(d.controlRadius),
            side: BorderSide(color: glass.regular.highlight),
          ),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: overlay(.06),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(d.controlRadius),
        borderSide: BorderSide.none,
      ),
      // UI-021: the light accent, the deep one has 3.3:1 on the field.
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(d.controlRadius),
        borderSide: BorderSide(color: c.textLink, width: 2),
      ),
      labelStyle: textTheme.bodyMedium?.copyWith(color: c.textSecondary),
      hintStyle: textTheme.bodyMedium?.copyWith(color: tertiary),
      // BUG-315: Material cuts both to one line, and what to do is at the end.
      // Four, not three: the round field has wider margins (DSN-053).
      errorMaxLines: 4,
      helperMaxLines: 4,
    ),
    // BUG-147: the same pair as a selected chip. Material's default is the
    // `secondaryContainer` of its own dark scheme, a bright teal.
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.focusFill : overlay(.06),
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? c.textPrimary.withValues(alpha: .38)
              : s.contains(WidgetState.selected)
              ? c.focusLabel
              : c.textPrimary,
        ),
        side: WidgetStatePropertyAll(BorderSide(color: overlay(.14))),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: overlay(.06),
      selectedColor: c.focusFill,
      labelStyle: textTheme.labelLarge?.copyWith(fontSize: t.caption + 1),
      secondaryLabelStyle: textTheme.labelLarge?.copyWith(
        fontSize: t.caption + 1,
        color: c.focusLabel,
      ),
      side: BorderSide.none,
      shape: const StadiumBorder(),
      showCheckmark: false,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.bgElevated.withValues(alpha: .96),
      indicatorColor: KColors.accent.withValues(alpha: .22),
      surfaceTintColor: Colors.transparent,
      // BUG-122: the pill is a faint accent tint, so the selected icon is
      // light; Material's default (onSecondaryContainer) was dark on dark.
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 24,
          color: states.contains(WidgetState.selected)
              ? c.textPrimary
              : c.textSecondary,
        ),
      ),
      labelTextStyle: WidgetStatePropertyAll(textTheme.labelSmall),
      height: 64,
    ),
    // UI-021: text buttons take the light accent (textLink, 10:1 on the
    // background); the deep accent (primary) has only 3.7:1 as text.
    // UI-021: the caret in the light accent (3.3:1 in the deep one).
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.textLink,
      selectionHandleColor: c.textLink,
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: c.textLink),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: KColors.accent,
      linearTrackColor: overlay(.2),
    ),
    // DSN-030 polish: the toast is a glass plaque of a panel, not a bar
    // across the whole window; on a computer and a TV it keeps a readable
    // width in the middle. The action («Отменить») takes the light accent:
    // Material's default (inversePrimary → onPrimary) was dark on dark.
    snackBarTheme: SnackBarThemeData(
      backgroundColor: glass.thick.fallback,
      elevation: 0,
      actionTextColor: c.textLink,
      disabledActionTextColor: tertiary,
      closeIconColor: c.textSecondary,
      width: wide ? (formFactor == FormFactor.tv ? 480 : 560) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(d.panelRadius),
        side: rim,
      ),
      // The raw text theme has no family (ThemeData.fontFamily only goes
      // into its own text theme): the message was in the fallback font.
      contentTextStyle: textTheme.bodyMedium?.copyWith(
        fontFamily: family,
        fontFamilyFallback: kFontFallback,
      ),
      behavior: SnackBarBehavior.floating,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: c.textSecondary,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(d.controlRadius),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(overlay(.18)),
    ),
    // DSN-013: one token-driven transition on every platform (motion.page),
    // so pages move the same way everywhere; Reduce Motion is a short fade.
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final p in TargetPlatform.values)
          // UI-073: the push from the right and the swipe back from the
          // edge of the screen on an iPhone and iPad.
          // DSN-046: and on Android, the same on every touch screen.
          p:
              (p == TargetPlatform.iOS || p == TargetPlatform.android) &&
                  formFactor == FormFactor.phone
              ? const KCupertinoTransitionsBuilder()
              : const KPageTransitionsBuilder(),
      },
    ),
  );
}

/// Scrolling of the touch layout (DSN-046): the list gives and springs back
/// at its ends on Android as on iOS, without the stretch or the glow.
class KScrollBehavior extends MaterialScrollBehavior {
  const KScrollBehavior(this.formFactor);

  final FormFactor formFactor;

  bool get _touch => formFactor == FormFactor.phone;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) => _touch
      ? const BouncingScrollPhysics(
          decelerationRate: ScrollDecelerationRate.normal,
        )
      : super.getScrollPhysics(context);

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => _touch ? child : super.buildOverscrollIndicator(context, child, details);

  @override
  bool shouldNotify(KScrollBehavior oldDelegate) =>
      formFactor != oldDelegate.formFactor;
}

/// Page transition of the app (DSN-013, 01 §4.7): the new page fades in
/// and rises by [rise] of its height over `motion.page` on the standard
/// curve; the page below stays put.
///
/// Reduce Motion (UI-021): when the system asks to remove animations
/// (`MediaQuery.disableAnimations`: "Remove animations" on Android, "Reduce
/// Motion" on iOS and macOS, "Show animations" off on Windows, GNOME's
/// "Reduce animation") or the app's own setting ([PaMotionSettings]) is
/// on, the page only fades in over the previous one, without moving.
/// [KPageTransitionsBuilder]'s backdrop with the iOS push and its swipe back
/// (UI-073); Reduce Motion keeps the cross-fade.
class KCupertinoTransitionsBuilder extends KPageTransitionsBuilder {
  const KCupertinoTransitionsBuilder();

  static const _ios = CupertinoPageTransitionsBuilder();

  @override
  Duration get transitionDuration => _ios.transitionDuration;

  @override
  Duration get reverseTransitionDuration => _ios.reverseTransitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => PaMotion.of(context).reduceMotion
      ? super.buildTransitions(
          route,
          context,
          animation,
          secondaryAnimation,
          child,
        )
      : _ios.buildTransitions(
          route,
          context,
          animation,
          secondaryAnimation,
          KPageTransitionsBuilder.withBackdrop(route, child),
        );
}

class KPageTransitionsBuilder extends PageTransitionsBuilder {
  const KPageTransitionsBuilder();

  /// How far the incoming page rises, as a fraction of its height.
  static const rise = .02;

  @override
  Duration get transitionDuration => PaTokens.motionPage.duration;

  @override
  Duration get reverseTransitionDuration => PaTokens.motionPage.duration;

  /// [child] over the background of its page.
  static Widget withBackdrop(PageRoute<Object?> route, Widget child) {
    // DSN-030: the palette background and ambient light under every page.
    // The first page of a nested navigator (a shell section) shows the
    // shell's own backdrop through, so the light runs on unbroken under
    // the glass chrome; pages pushed over it cover it with their own.
    final nav = route.navigator;
    final nestedRoot =
        route.isFirst &&
        nav != null &&
        Navigator.maybeOf(nav.context, rootNavigator: true) != nav;
    // DSN-061: on a TV the light of the room belongs to one of them.
    return TvLightPage(
      route: route,
      child: nestedRoot ? child : KBackdrop(child: child),
    );
  }

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final m = PaMotion.of(context);
    child = withBackdrop(route, child);
    if (m.reduceMotion) {
      return FadeTransition(
        key: const ValueKey('reduced-motion-transition'),
        opacity: animation.drive(CurveTween(curve: Curves.easeOut)),
        child: child,
      );
    }
    final curved = animation.drive(CurveTween(curve: m.tokens.page.curve));
    return FadeTransition(
      key: const ValueKey('page-transition'),
      opacity: curved,
      child: SlideTransition(
        position: curved.drive(
          Tween(begin: const Offset(0, rise), end: Offset.zero),
        ),
        child: child,
      ),
    );
  }
}
