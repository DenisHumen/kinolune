// SPDX-License-Identifier: MPL-2.0
//
// The buttons «Войти через Google» and «Войти через Apple» (DSN-054). The
// one place of the app whose look is not ours to choose:
//
// - Google (developers.google.com/identity/branding-guidelines, read
//   2026-12-25): the light theme — fill #FFFFFF, a line of #747775 inside,
//   words #1F1F1F, 12 before the mark and 10 after it, a capsule; the mark
//   in its own colours only; as prominent as every other way in.
// - Apple (HIG «Sign in with Apple», read 2026-12-25): on a dark page the
//   white button with a black logo and black words, no smaller than its
//   neighbours, the title one of three phrases.
//
// So both are the same white capsule. A way that is not there yet is no
// button of its brand: the same size and place, quiet, with «Скоро».
//
// The marks are the files the two companies give out (assets/signin/
// README.md); without a file the button has its words and nothing that
// imitates the mark.

import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'account_backend.dart';
import 'sign_in_ways.dart';

/// The official marks this build carries.
abstract final class SignInMarks {
  static const _files = {
    AccountProvider.google: 'assets/signin/google-g.svg',
    AccountProvider.apple: 'assets/signin/apple-logo.svg',
  };

  static final Future<Set<AccountProvider>> _found = () async {
    try {
      final all = (await AssetManifest.loadFromAssetBundle(rootBundle))
          .listAssets()
          .toSet();
      return {
        for (final MapEntry(:key, :value) in _files.entries)
          if (all.contains(value)) key,
      };
    } catch (_) {
      return const <AccountProvider>{};
    }
  }();
}

// Given by the brands, not by the palette.
const _brandFill = Color(0xFFFFFFFF); // color-ignore: Google, Apple
const _brandLine = Color(0xFF747775); // color-ignore: Google
const _googleWords = Color(0xFF1F1F1F); // color-ignore: Google
const _appleWords = Color(0xFF000000); // color-ignore: Apple

class SignInButton extends StatelessWidget {
  const SignInButton({
    super.key,
    required this.way,
    this.onTap,
    this.busy = false,
    this.autofocus = false,
  });

  final SignInWay way;

  /// Null: not now. A way that is «soon» never does anything.
  final VoidCallback? onTap;

  /// Its page is being opened.
  final bool busy;
  final bool autofocus;

  /// The height of both buttons, before large text.
  static double heightOf(KDensity d) => d.isTv ? 46 : 52;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final ready = way.ready;
    final height = heightOf(d);
    final words = !ready
        ? KColors.textSecondary
        : way.provider == AccountProvider.google
        ? _googleWords
        : _appleWords;
    final note = signInWayNote(l, way);
    final style = Theme.of(context).textTheme.labelLarge?.copyWith(
      color: words,
      fontSize: height * .33,
      height: 1.2,
      fontWeight: FontWeight.w600,
      letterSpacing: -.1,
    );
    return KFocusable(
      onActivate: ready ? onTap : null,
      // The remote and Tab pass by what cannot be pressed.
      focusable: ready,
      disabled: !ready || onTap == null,
      autofocus: autofocus && ready,
      radius: 999,
      light: false,
      ownNode: true,
      focusScale: d.focusScaleButton,
      semanticLabel: signInWaySemantics(l, way),
      builder: (context, active) => Container(
        constraints: BoxConstraints(minHeight: height),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        decoration: BoxDecoration(
          color: ready ? _brandFill : KColors.onArt.withValues(alpha: .07),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: ready ? _brandLine : KColors.onArt.withValues(alpha: .14),
          ),
        ),
        child: ExcludeSemantics(
          child: Row(
            children: [
              FutureBuilder<Set<AccountProvider>>(
                future: SignInMarks._found,
                builder: (context, found) =>
                    found.data?.contains(way.provider) != true
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsetsDirectional.only(end: 10),
                        child: Opacity(
                          opacity: ready ? 1 : .6,
                          child: SvgPicture.asset(
                            SignInMarks._files[way.provider]!,
                            height: height * .42,
                          ),
                        ),
                      ),
              ),
              Expanded(child: Text(signInWayTitle(l, way), style: style)),
              if (busy)
                SizedBox.square(
                  dimension: 26,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: KColors.lens,
                    ),
                    child: const PaMoonRing(busy: true, inset: 2),
                  ),
                )
              else if (ready)
                Icon(Icons.arrow_forward_rounded, size: 20, color: words)
              else if (note != null)
                Text(
                  note,
                  style: style?.copyWith(
                    fontSize: height * .27,
                    fontWeight: FontWeight.w500,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
