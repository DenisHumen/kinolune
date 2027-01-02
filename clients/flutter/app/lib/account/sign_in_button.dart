// SPDX-License-Identifier: MPL-2.0
//
// The buttons «Войти через Google» and «Войти через Apple» (DSN-054). The
// one place of the app whose look is not ours to choose:
//
// - Google (developers.google.com/identity/branding-guidelines, read
//   2026-12-25): the light theme — fill #FFFFFF, a line of #747775 inside,
//   words #1F1F1F; 12 before the mark and 10 after it, 16 and 12 on iOS; the
//   mark in its own colours only; as prominent as every other way in. The
//   words are to be set in Google Sans, which this app does not carry: they
//   are in the app's own face (the owner's decision, DSN-054).
// - Apple (HIG «Sign in with Apple», read 2026-12-25): on a dark page the
//   white button with a black logo and black words, no smaller than its
//   neighbours; the file of the logo is as tall as the button, its margins
//   are part of it; the words about 43 % of the height, the system face.
//
// So both are the same white capsule, their marks on one vertical line and
// their words on another, of one size ([SignInButtons]). A way that is not
// there yet is no button of its brand: the same size and place, quiet, with
// «Скоро» and Apple's own white logo, which is the one for dark grounds.
//
// The marks are the files the two companies give out (assets/signin/
// README.md), never tinted, faded or cut; without a file the button has its
// words and nothing that imitates the mark.
//
// On an iPhone, an iPad and a Mac the ready way of Apple is Apple's own button
// (ASAuthorizationAppleIDButton, darwin/AppleSignIn): the system draws the
// logo and the words, and the page keeps the press, the focus and what a
// screen reader says (BUG-447). It stands in the middle of the capsule, so
// Google's mark and words stand there too.

import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show AssetManifest, StandardMessageCodec, rootBundle;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../l10n/l10n.dart';
import '../platform/app_menu.dart' show AppMenuModel;
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'account_backend.dart';
import 'apple_sheet.dart' show appleDrawsButton, pictureOfAppleButton;
import 'sign_in_ways.dart';

/// The official marks this build carries.
abstract final class SignInMarks {
  /// A picture, not the SVG: Google draws the colours of its mark with a
  /// conic gradient that flutter_svg does not know (assets/signin/README.md).
  static const google = 'assets/signin/google-g.png';

  /// For the white button.
  static const appleBlack = 'assets/signin/apple-logo-black.svg';

  /// For the dark capsule of «Скоро».
  static const appleWhite = 'assets/signin/apple-logo-white.svg';

  static const all = [google, appleBlack, appleWhite];

  /// Not a file: the system has a button of its own ([_AppleOwnButton]).
  static const appleOwn = 'system:apple-button';

  /// Draws [file] in tests in place of the artwork: Apple's files are not in
  /// the repository yet.
  @visibleForTesting
  static Widget Function(String file)? debugDraw;

  /// Stands in tests where Apple's own button is.
  @visibleForTesting
  static WidgetBuilder? debugAppleOwn;

  static String of(SignInWay way) => switch (way.provider) {
    AccountProvider.google => google,
    AccountProvider.apple => way.ready ? appleBlack : appleWhite,
  };

  /// The marks once looked for: from then on the button has them in its first
  /// frame, and its words do not move.
  static Set<String>? _known;

  static Future<Set<String>> _find() async {
    if (_known case final known?) return known;
    try {
      final files = (await AssetManifest.loadFromAssetBundle(rootBundle))
          .listAssets()
          .toSet();
      return _known = {
        ...files.intersection(all.toSet()),
        if (await appleDrawsButton()) appleOwn,
      };
    } catch (_) {
      return const <String>{};
    }
  }
}

// Given by the brands, not by the palette.
const _brandFill = Color(0xFFFFFFFF); // color-ignore: Google, Apple
const _brandLine = Color(0xFF747775); // color-ignore: Google
const _googleWords = Color(0xFF1F1F1F); // color-ignore: Google
const _appleWords = Color(0xFF000000); // color-ignore: Apple

/// Google's margins round its mark (before, after).
(double, double) get _googleMargins =>
    defaultTargetPlatform == TargetPlatform.iOS ? (16, 12) : (12, 10);

/// What the words keep to the end of the button, and to its start when there
/// is no mark.
const _side = 20.0;

/// How the buttons of one page are laid out: all of them the same.
@immutable
class _Fit {
  const _Fit({
    required this.height,
    required this.words,
    required this.marks,
    required this.under,
    required this.own,
  });

  /// Before large text.
  final double height;

  /// The size of the words.
  final double words;

  /// The files there are.
  final Set<String> marks;

  /// «Скоро» stands under the name of its way, not at the end of the line.
  final bool under;

  /// Apple's button is the system's own, and it stands in the middle.
  final bool own;

  /// The words of ours. Apple's own button takes the size of its words from
  /// its height, not from the system's text size: beside it both buttons and
  /// both words grow alike, so that Apple's is never the smaller (BUG-480).
  TextScaler scaler(BuildContext context) {
    final system = MediaQuery.textScalerOf(context);
    if (!own) return system;
    return TextScaler.linear((system.scale(words) / words).clamp(1, _grows));
  }

  /// Both buttons beside Apple's own one.
  double tall(BuildContext context) => scaler(context).scale(height);

  /// How much they grow at the most: the words stay on one line of a phone.
  static const _grows = 1.4;

  double get markSide => height * .42;

  /// From the edge of the button to its words: Google's margins and mark.
  double get lead {
    if (marks.isEmpty) return _side;
    final (before, after) = _googleMargins;
    return before + markSide + after;
  }

  TextStyle? style(BuildContext context) => Theme.of(context)
      .textTheme
      .labelLarge
      ?.copyWith(
        fontSize: words,
        height: 1.2,
        fontWeight: FontWeight.w500,
        letterSpacing: -.2,
      );

  TextStyle? noteStyle(BuildContext context) =>
      style(context)?.copyWith(fontSize: math.min(words, height * .3));
}

/// The ways to sign in, one under the other, equal in everything the brands
/// let us choose.
class SignInButtons extends StatelessWidget {
  const SignInButtons({
    super.key,
    required this.ways,
    required this.onSignIn,
    this.openingWith,
  });

  final List<SignInWay> ways;

  /// Null: not now.
  final ValueChanged<AccountProvider>? onSignIn;

  /// The way whose page is being opened.
  final AccountProvider? openingWith;

  /// The height of a button, before large text.
  static double heightOf(KDensity d) => d.isTv ? 46 : 52;

  _Fit _fit(BuildContext context, double width, Set<String> marks) {
    final l = context.l10n;
    final height = heightOf(KDensity.of(context));
    double wide(String text, TextStyle? style, TextScaler scaler) {
      final p = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = p.width;
      p.dispose();
      return w;
    }

    bool fits(_Fit f, {required bool notes}) => ways.every((w) {
      final note = notes ? signInWayNote(l, w) : null;
      return f.lead +
              wide(signInWayTitle(l, w), f.style(context), f.scaler(context)) +
              (note == null
                  ? 0
                  : 14 + wide(note, f.noteStyle(context), f.scaler(context))) +
              _side +
              2 <=
          width;
    });

    final own =
        marks.contains(SignInMarks.appleOwn) &&
        ways.any((w) => w.ready && w.provider == AccountProvider.apple);
    final files = marks.difference(const {SignInMarks.appleOwn});
    _Fit fit(double part, bool under) => _Fit(
      height: height,
      words: height * part,
      marks: files,
      under: under,
      own: own,
    );
    // Apple's 43 %, then a little less for a narrow page, then «Скоро» goes
    // to a line of its own; very large text breaks between words.
    // Beside the button Apple draws the words are as large as there.
    for (final part in own ? const [.37, .34] : const [.43, .4, .37, .34]) {
      if (fits(fit(part, false), notes: true)) return fit(part, false);
    }
    for (final part in const [.43, .4, .37]) {
      if (fits(fit(part, true), notes: false)) return fit(part, true);
    }
    return fit(.34, true);
  }

  @override
  Widget build(BuildContext context) {
    final tv = KDensity.of(context).isTv;
    final first = ways.where((w) => w.ready).firstOrNull;
    return FutureBuilder<Set<String>>(
      future: SignInMarks._find(),
      initialData: SignInMarks._known,
      builder: (context, found) => LayoutBuilder(
        builder: (context, box) {
          final marks = {
            ...SignInMarks.debugDraw != null
                ? SignInMarks.all
                : found.data ?? const <String>{},
            if (SignInMarks.debugAppleOwn != null) SignInMarks.appleOwn,
          };
          final fit = _fit(context, box.maxWidth, marks);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, w) in ways.indexed) ...[
                // The line of the focus stands clear of its neighbour.
                if (i > 0) SizedBox(height: tv ? 18 : 12),
                SignInButton._(
                  key: switch (w.provider) {
                    AccountProvider.apple => const ValueKey(
                      'account-sign-in-apple',
                    ),
                    AccountProvider.google => const ValueKey(
                      'account-sign-in-google',
                    ),
                  },
                  way: w,
                  fit: fit,
                  busy: openingWith == w.provider,
                  autofocus: tv && identical(w, first),
                  onTap: onSignIn == null ? null : () => onSignIn!(w.provider),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class SignInButton extends StatelessWidget {
  const SignInButton._({
    super.key,
    required this.way,
    required _Fit fit,
    this.onTap,
    this.busy = false,
    this.autofocus = false,
  }) : _f = fit;

  final SignInWay way;
  final _Fit _f;

  /// Null: not now. A way that is «soon» never does anything.
  final VoidCallback? onTap;

  /// Its page is being opened.
  final bool busy;
  final bool autofocus;

  /// The mark in the middle of the room before the words. Apple's file is as
  /// tall as the button and wider than what one sees of it: its own margins
  /// go over the room, nothing is cut.
  Widget _mark() {
    final file = SignInMarks.of(way);
    final (before, after) = _googleMargins;
    if (!_f.marks.contains(file)) return SizedBox(width: _f.lead);
    final height = way.provider == AccountProvider.apple
        ? _f.height
        : _f.markSide;
    final art =
        SignInMarks.debugDraw?.call(file) ??
        (file.endsWith('.png')
            ? Image.asset(file, filterQuality: FilterQuality.medium)
            : SvgPicture.asset(file));
    return Padding(
      padding: EdgeInsetsDirectional.only(start: before, end: after),
      child: SizedBox(
        width: _f.markSide,
        height: _f.height - 2,
        child: OverflowBox(
          minWidth: 0,
          minHeight: 0,
          maxWidth: double.infinity,
          maxHeight: double.infinity,
          child: SizedBox(
            key: ValueKey(way.provider),
            height: height,
            child: FittedBox(fit: BoxFit.fitHeight, child: art),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final ready = way.ready;
    final words = !ready
        ? KColors.textSecondary
        : way.provider == AccountProvider.google
        ? _googleWords
        : _appleWords;
    final note = signInWayNote(l, way);
    final title = Text(
      signInWayTitle(l, way),
      style: _f.style(context)?.copyWith(color: words),
      textScaler: _f.scaler(context),
    );
    final soon = note == null
        ? null
        : Text(note, style: _f.noteStyle(context)?.copyWith(color: words));
    final spoken = signInWaySemantics(l, way);
    if (ready && way.provider == AccountProvider.apple && _f.own) {
      return _press(
        d,
        spoken,
        _AppleOwnButton(
          height: _f.tall(context),
          radius: _f.tall(context) / 2,
          busy: busy,
        ),
      );
    }
    // Half of its height before large text: a capsule while it has one line,
    // calm corners when the words take more.
    final radius = (_f.own ? _f.tall(context) : _f.height) / 2;
    final face = Container(
      constraints: _f.own
          ? BoxConstraints.tightFor(height: _f.tall(context))
          : BoxConstraints(minHeight: _f.height),
      decoration: BoxDecoration(
        color: ready ? _brandFill : KColors.onArt.withValues(alpha: .07),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: ready ? _brandLine : KColors.onArt.withValues(alpha: .14),
        ),
      ),
      child: ExcludeSemantics(
        child: _f.own
            ? Stack(
                alignment: AlignmentDirectional.centerEnd,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _mark(),
                      Flexible(
                        child: FittedBox(fit: BoxFit.scaleDown, child: title),
                      ),
                      const SizedBox(width: _side),
                    ],
                  ),
                  if (busy)
                    const Padding(
                      padding: EdgeInsetsDirectional.only(end: 13),
                      child: _Busy(),
                    ),
                ],
              )
            : Row(
                children: [
                  _mark(),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: soon == null || !_f.under
                          ? title
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                title,
                                const SizedBox(height: 2),
                                soon,
                              ],
                            ),
                    ),
                  ),
                  if (busy)
                    const _Busy()
                  else if (soon != null && !_f.under) ...[
                    const SizedBox(width: 14),
                    soon,
                  ],
                  SizedBox(width: busy ? 13 : _side),
                ],
              ),
      ),
    );
    // Not a button yet: nothing to press, the remote and Tab pass by it.
    if (!ready) {
      return Semantics(
        container: true,
        button: true,
        enabled: false,
        label: spoken,
        child: face,
      );
    }
    return _press(d, spoken, face);
  }

  Widget _press(KDensity d, String spoken, Widget face) => KFocusable(
    onActivate: onTap,
    disabled: onTap == null,
    autofocus: autofocus,
    radius: _f.height / 2,
    light: false,
    ownNode: true,
    focusScale: d.focusScaleButton,
    semanticLabel: spoken,
    builder: (context, active) => face,
  );
}

/// The turning moon of a way whose page is being opened.
class _Busy extends StatelessWidget {
  const _Busy();

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 26,
    child: DecoratedBox(
      decoration: BoxDecoration(shape: BoxShape.circle, color: KColors.lens),
      child: const PaMoonRing(busy: true, inset: 2),
    ),
  );
}

/// The button the system draws (AppleSignInButtonFactory in Swift). Nothing
/// of a touch reaches it: one press, that of the page.
///
/// A view of the system lies over the picture of Flutter: a window opened on
/// the page neither blurs it nor covers it evenly (BUG-499). So under a
/// window a picture of the same button stands in its place.
///
/// On a Mac the picture stands there always: VoiceOver sees only the view of
/// the system there and nothing else of the page (BUG-714).
class _AppleOwnButton extends StatefulWidget {
  const _AppleOwnButton({
    required this.height,
    required this.radius,
    required this.busy,
  });

  static const _type = 'app.kinolune/apple_sign_in_button';

  final double height;
  final double radius;
  final bool busy;

  @override
  State<_AppleOwnButton> createState() => _AppleOwnButtonState();
}

class _AppleOwnButtonState extends State<_AppleOwnButton> {
  Uint8List? _picture;

  /// The system gave no picture.
  bool _none = false;

  /// What [_picture] was asked for.
  (Size, double, double, Locale?)? _asked;

  Future<void> _draw(Size size, double scale, Locale? language) async {
    final asked = (size, widget.radius, scale, language);
    if (asked == _asked || size.isEmpty || !size.isFinite) return;
    _asked = asked;
    final picture = await pictureOfAppleButton(
      size: size,
      radius: widget.radius,
      scale: scale,
    );
    if (!mounted || asked != _asked) return;
    setState(() {
      _picture = picture;
      _none = picture == null;
    });
  }

  /// A page inside a tab does not learn from its own route of a window over
  /// the whole app: the shell does.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: AppMenuModel.instance,
    builder: (context, _) => _button(
      context,
      covered:
          !(ModalRoute.isCurrentOf(context) ?? true) ||
          AppMenuModel.instance.covered &&
              Navigator.maybeOf(context) !=
                  Navigator.maybeOf(context, rootNavigator: true),
    ),
  );

  Widget _button(BuildContext context, {required bool covered}) {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final scale = MediaQuery.devicePixelRatioOf(context);
    final language = Localizations.maybeLocaleOf(context);
    return SizedBox(
      height: widget.height,
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: LayoutBuilder(
            builder: (context, box) {
              unawaited(_draw(box.biggest, scale, language));
              final picture = _picture;
              return Stack(
                fit: StackFit.expand,
                children: [
                  // Under the view as well: it takes a moment to come back.
                  if (picture != null)
                    Image.memory(
                      picture,
                      key: const ValueKey('apple-button-picture'),
                      fit: BoxFit.fill,
                      gaplessPlayback: true,
                    ),
                  if (mac ? _none : picture == null || !covered)
                    _system(context),
                  if (widget.busy)
                    const Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Padding(
                        padding: EdgeInsetsDirectional.only(end: 13),
                        child: _Busy(),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _system(BuildContext context) {
    if (SignInMarks.debugAppleOwn case final own?) return own(context);
    final params = {'radius': widget.radius};
    const codec = StandardMessageCodec();
    // Its corners are given once, when it is made.
    final key = ValueKey(widget.radius);
    return defaultTargetPlatform == TargetPlatform.macOS
        ? AppKitView(
            key: key,
            viewType: _AppleOwnButton._type,
            creationParams: params,
            creationParamsCodec: codec,
          )
        : UiKitView(
            key: key,
            viewType: _AppleOwnButton._type,
            creationParams: params,
            creationParamsCodec: codec,
          );
  }
}
