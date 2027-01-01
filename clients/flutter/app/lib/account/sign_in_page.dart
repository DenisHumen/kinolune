// SPDX-License-Identifier: MPL-2.0
//
// Signing in, drawn in glass and light (DSN-054) over the model of SUB-040:
//
// - [SignInChoice]: the moon, what an account is for in one line, the ways
//   in, and the way on without one. What went wrong last time stands over
//   the ways, which are the way to try again.
// - [SignInWaiting]: the browser is open. The confirmation code is the
//   largest thing on the page; a computer and a TV show the QR code beside
//   it, in the place the moon had.
//
// It is one moon: it travels between the two ([MoonFlight]).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../integration/player.dart' show ScrollFade;
import '../flavor.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart';
import '../widgets/k_panel.dart';
import '../widgets/kinolune_plus.dart' show kinolunePlusLaunched;
import '../widgets/qr_code.dart';
import 'account_backend.dart';
import 'account_controller.dart';
import 'sign_in_button.dart';

bool _large(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(16) / 16 > 1.35;

/// The moon, and the words beside it or under it, in the middle of the
/// page; the page scrolls only when the text is too large for it.
class _MoonAndWords extends StatelessWidget {
  const _MoonAndWords({
    required this.moon,
    required this.words,
    this.aside,
    this.small = false,
    this.needs = 450,
  });

  final Widget Function(double size) moon;
  final Widget Function(BuildContext context, bool centred) words;

  /// Takes the place of the moon at the side.
  final Widget? aside;

  /// The words are more important here.
  final bool small;

  /// What the words and their buttons take under each other: the moon has
  /// the rest, so the ways in are in sight without scrolling.
  final double needs;

  /// Very large text: what is pressed or entered comes before what explains
  /// it, or it would be a page further down.
  static bool wordsLast(BuildContext context) =>
      _large(context) && !KDensity.of(context).isTv;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final insets = MediaQuery.paddingOf(context);
    final large = _large(context);
    return LayoutBuilder(
      builder: (context, box) {
        final beside = box.maxWidth >= 720 && box.maxWidth > box.maxHeight;
        final height = box.maxHeight;
        // Above the tab bar and the mini player.
        final room = height - insets.bottom;
        final Widget page;
        if (beside) {
          final side = math.min(room * .8, box.maxWidth * .36);
          page = Row(
            children: [
              Expanded(
                flex: 11,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [words(context, false)],
                ),
              ),
              SizedBox(width: d.isTv ? 40 : 64),
              Expanded(
                flex: 9,
                child: Center(child: aside ?? moon(side.clamp(120.0, 440.0))),
              ),
            ],
          );
        } else {
          final side = math
              .min(
                math.min(
                  room * (large ? .12 : (small ? .2 : .36)),
                  room - needs,
                ),
                box.maxWidth * .68,
              )
              .clamp(large || room < 600 ? 64.0 : 84.0, 340.0);
          // Very large text on a phone: the code itself comes first.
          final bare = large && small && box.maxWidth < 600;
          page = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!bare) ...[moon(side), SizedBox(height: side * .06)],
              words(context, true),
              if (aside case final a? when box.maxWidth >= 600) ...[
                const SizedBox(height: 32),
                a,
              ],
            ],
          );
        }
        return ScrollFade(
          extent: 24,
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: Center(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    d.pageInsets.left,
                    4,
                    d.pageInsets.right,
                    insets.bottom + 20,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: beside ? 1060 : 440),
                    child: page,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.title, this.text, {required this.centred});

  final String title;

  /// Null: what to do stands below in steps.
  final String? text;
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final align = centred ? TextAlign.center : TextAlign.start;
    return Column(
      crossAxisAlignment: centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          // Large already: it grows less than the words, which need the room.
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.3,
            child: Text(title, textAlign: align, style: theme.headlineLarge),
          ),
        ),
        if (text case final text?) ...[
          const SizedBox(height: 10),
          _About(text, centred: centred),
        ],
      ],
    );
  }
}

/// What the page is about, in a sentence or two.
class _About extends StatelessWidget {
  const _About(this.text, {required this.centred});

  final String text;
  final bool centred;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 440),
    child: Text(
      text,
      textAlign: centred ? TextAlign.center : TextAlign.start,
      style: Theme.of(context).textTheme.bodyLarge
          ?.copyWith(color: KColors.textSecondary),
    ),
  );
}

/// The ways to sign in.
class SignInChoice extends StatelessWidget {
  const SignInChoice({
    super.key,
    required this.controller,
    required this.moon,
    required this.onSignIn,
    this.openingWith,
    this.errorText,
    this.onSkip,
  });

  final AccountController controller;
  final Widget Function(double size) moon;
  final ValueChanged<AccountProvider> onSignIn;

  /// The way whose page is being opened.
  final AccountProvider? openingWith;

  /// Why the last try did not work.
  final String? errorText;

  /// «Продолжить без аккаунта»; null where there is nothing to go on to.
  final VoidCallback? onSkip;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    // Nothing is promised that cannot be had yet.
    final about = kinolunePlusLaunched
        ? l.accountPageFor
        : AppFlavor.isFull
        ? l.accountPageForSoon
        // A store takes no promises (PKG-013).
        : l.accountPageForNow;
    final last = _MoonAndWords.wordsLast(context);
    // BUG-794: the window has closed, its answer waits for the net.
    final away = controller.busy && controller.reconnecting;
    return _MoonAndWords(
      moon: moon,
      needs: errorText == null && !away ? 450 : 520,
      words: (context, centred) => Column(
        key: const ValueKey('account-signed-out'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: centred
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.start,
        children: [
          _Title(l.accountPageTitle, last ? null : about, centred: centred),
          SizedBox(height: d.isTv ? 24 : 26),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (errorText case final e?) ...[
                  _Trouble(code: controller.error, text: e),
                  const SizedBox(height: 14),
                ],
                if (away) ...[
                  _Status(controller: controller, centred: centred),
                  const SizedBox(height: 14),
                ],
                SignInButtons(
                  ways: controller.signInWays,
                  openingWith: openingWith,
                  onSignIn: controller.busy ? null : onSignIn,
                ),
              ],
            ),
          ),
          if (last) ...[
            const SizedBox(height: 18),
            _About(about, centred: centred),
          ],
          SizedBox(height: d.isTv ? 20 : 18),
          Wrap(
            alignment: centred ? WrapAlignment.center : WrapAlignment.start,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (away)
                KButton(
                  key: const ValueKey('account-cancel-sign-in'),
                  label: l.commonCancel,
                  onPressed: controller.cancelSignIn,
                ),
              if (onSkip != null)
                KButton(
                  key: const ValueKey('account-skip'),
                  label: l.accountPageSkip,
                  onPressed: onSkip,
                ),
            ],
          ),
          SizedBox(height: d.isTv ? 14 : 22),
          _Legal(centred: centred),
        ],
      ),
    );
  }
}

/// What is kept about the person, quiet, last on the page. There are no
/// terms of the account to link yet; those of the subscription are a draft
/// and say nothing about it (docs/tasks/DSN/DSN-054.md).
class _Legal extends StatelessWidget {
  const _Legal({required this.centred});

  final bool centred;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Align(
      alignment: centred ? Alignment.center : AlignmentDirectional.centerStart,
      child: FilterPill(
        key: const ValueKey('account-privacy'),
        selected: false,
        label: l.accountPagePrivacy,
        semanticLabel: l.accountPrivacy,
        onTap: () => unawaited(
          openExternalLink(privacyPolicyUrl(context.l10n.localeName)),
        ),
      ),
    );
  }
}

/// What stopped the last try, over the buttons that try again. Read out as
/// soon as it appears.
class _Trouble extends StatelessWidget {
  const _Trouble({required this.code, required this.text});

  final String? code;
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('account-sign-in-error'),
    liveRegion: true,
    container: true,
    child: KPanel(
      borderRadius: BorderRadius.circular(KDensity.of(context).panelRadius),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      child: Row(
        children: [
          Icon(
            switch (code) {
              'network' => Icons.wifi_off_rounded,
              'denied' => Icons.undo_rounded,
              'expired' || 'id_token_reused' => Icons.schedule_rounded,
              _ => Icons.cloud_off_rounded,
            },
            size: 22,
            // To cancel is no fault.
            color: code == 'denied'
                ? KColors.textSecondary
                : KColors.statusProblem,
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
          ),
        ],
      ),
    ),
  );
}

/// The sign-in page is open somewhere else; this page shows its code.
class SignInWaiting extends StatelessWidget {
  const SignInWaiting({
    super.key,
    required this.controller,
    required this.moon,
    required this.onOpen,
    required this.opened,
    required this.onCopied,
  });

  final AccountController controller;
  final Widget Function(double size) moon;

  /// Opens the page in the browser of this device.
  final ValueChanged<Uri> onOpen;

  /// It was opened on this device already.
  final bool opened;

  /// The code went to the clipboard.
  final VoidCallback onCopied;

  /// Whether this device has a browser a person can use.
  static bool canBrowse(BuildContext context) =>
      !KDensity.of(context).isTv ||
      defaultTargetPlatform != TargetPlatform.android;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final url = controller.pendingUrl;
    final code = controller.pendingCode;
    final phone = FormFactorScope.of(context) == FormFactor.phone;
    // The page would cover the code on a phone: the code goes with it.
    final copyFirst = phone && code != null && !opened;
    final browser = url != null && canBrowse(context);
    final last = _MoonAndWords.wordsLast(context);
    final about = copyFirst
        ? l.accountPageCopyFirst
        : code == null
        ? l.accountPageNoCode
        : l.accountPageOpened;
    return _MoonAndWords(
      moon: moon,
      small: true,
      needs: 480,
      aside:
          url == null ||
              !controller.pendingAnywhere ||
              (phone && MediaQuery.sizeOf(context).shortestSide < 600)
          ? null
          : _Qr(url: url),
      words: (context, centred) => Column(
        key: const ValueKey('account-waiting'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: centred
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          _Title(
            d.isTv
                ? l.accountPagePhoneTitle
                : code == null
                ? l.accountWaitingBrowser
                : l.accountPageCodeTitle,
            d.isTv || last ? null : about,
            centred: centred,
          ),
          if (d.isTv) ...[
            const SizedBox(height: 14),
            _Step(code == null ? null : 1, l.accountPagePhoneScan),
            if (code != null) ...[
              const SizedBox(height: 10),
              _Step(2, l.accountPagePhoneCode),
            ],
          ],
          if (code != null) ...[
            SizedBox(height: d.isTv ? 12 : 24),
            _Code(code: code, onCopied: onCopied),
          ],
          if (last) ...[
            const SizedBox(height: 16),
            _About(about, centred: centred),
          ],
          // Nothing is waited for before the page was opened.
          if (!copyFirst) ...[
            SizedBox(height: d.isTv ? 14 : 18),
            _Status(controller: controller, centred: centred),
          ],
          SizedBox(height: d.isTv ? 16 : 22),
          Wrap(
            alignment: centred ? WrapAlignment.center : WrapAlignment.start,
            spacing: d.isTv ? 20 : 12,
            runSpacing: 12,
            children: [
              if (browser && !d.isTv)
                KButton(
                  key: const ValueKey('account-open-browser'),
                  lens: true,
                  icon: copyFirst
                      ? Icons.copy_rounded
                      : Icons.open_in_new_rounded,
                  label: copyFirst
                      ? l.accountCopyCodeOpen
                      : l.accountOpenBrowser,
                  onPressed: () => onOpen(url),
                ),
              KButton(
                key: const ValueKey('account-cancel-sign-in'),
                tall: !d.isTv,
                autofocus: d.isTv,
                label: l.commonCancel,
                onPressed: controller.cancelSignIn,
              ),
              if (browser && d.isTv)
                KButton(
                  key: const ValueKey('account-open-browser'),
                  label: l.accountPageOpenHere,
                  onPressed: () => onOpen(url),
                ),
            ],
          ),
          // On a TV it stands under the QR code ([_Qr]).
          if (code != null && !d.isTv) ...[
            const SizedBox(height: 22),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Text(
                l.accountPageCodeSafety,
                textAlign: centred ? TextAlign.center : TextAlign.start,
                style: _noteStyle(context),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Words beside the main thing: on a phone small, across a desk and a room
/// as large as the page speaks.
TextStyle? _noteStyle(BuildContext context) {
  final theme = Theme.of(context).textTheme;
  return (FormFactorScope.of(context) == FormFactor.phone
          ? theme.bodyMedium
          : theme.bodyLarge)
      ?.copyWith(color: KColors.textSecondary);
}

/// One of the two things to do on the phone; null: there is only one.
class _Step extends StatelessWidget {
  const _Step(this.number, this.text);

  final int? number;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final side = MediaQuery.textScalerOf(context).scale(26);
    return MergeSemantics(
      child: Row(
        children: [
          if (number case final n?) ...[
            Container(
              width: side,
              height: side,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: KColors.overlay(.12),
              ),
              child: Text(
                '$n',
                style: theme.labelLarge?.copyWith(color: KColors.textPrimary),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(child: Text(text, style: theme.bodyLarge)),
        ],
      ),
    );
  }
}

/// The code, as large as the page lets it be.
class _Code extends StatelessWidget {
  const _Code({required this.code, required this.onCopied});

  final String code;
  final VoidCallback onCopied;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final text = Semantics(
      // Read out letter by letter.
      label: '${l.accountSignInCode}: ${code.split('').join(' ')}',
      excludeSemantics: true,
      // Never broken in two: a narrow page makes it smaller.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          code,
          maxLines: 1,
          // The size is the page's, not the reader's: it is large already.
          textScaler: TextScaler.noScaling,
          style: Theme.of(context).textTheme.displayMedium?.copyWith(
            fontSize: d.isTv ? 54 : 50,
            height: 1.1,
            letterSpacing: 3,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    if (d.isTv) {
      return KeyedSubtree(
        key: const ValueKey('account-sign-in-code'),
        child: text,
      );
    }
    return KPanel(
      key: const ValueKey('account-sign-in-code'),
      borderRadius: BorderRadius.circular(d.panelRadius),
      padding: const EdgeInsets.fromLTRB(22, 12, 10, 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: text),
          const SizedBox(width: 8),
          IconButton(
            key: const ValueKey('account-copy-code'),
            tooltip: l.accountPageCopy,
            icon: const Icon(Icons.copy_rounded),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: code));
              onCopied();
            },
          ),
        ],
      ),
    );
  }
}

/// One quiet line: the page is waited for, or the net is away.
class _Status extends StatelessWidget {
  const _Status({required this.controller, required this.centred});

  final AccountController controller;
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final away = controller.reconnecting;
    // Nothing the person has to do, so nothing red.
    return Semantics(
      key: const ValueKey('account-sign-in-status'),
      liveRegion: true,
      container: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (away) ...[
              Icon(
                Icons.wifi_off_rounded,
                size: 20,
                color: KColors.textSecondary,
              ),
              const SizedBox(width: 10),
            ],
            Flexible(
              child: Text(
                away ? l.accountReconnecting : l.accountPageWaiting,
                textAlign: centred && !away
                    ? TextAlign.center
                    : TextAlign.start,
                style: _noteStyle(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Qr extends StatelessWidget {
  const _Qr({required this.url});

  final Uri url;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 1100;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QrCodeView(
          data: url.toString(),
          size: d.isTv ? (_large(context) ? 190 : 230) : (wide ? 300 : 220),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: 300,
          child: Text(
            // The remote does not scroll a page of words: on a TV the note
            // is here, where there is room for it.
            d.isTv
                ? context.l10n.accountPageCodeSafety
                : context.l10n.accountPageQrHint,
            textAlign: TextAlign.center,
            style: _noteStyle(context),
          ),
        ),
      ],
    );
  }
}
