// SPDX-License-Identifier: MPL-2.0
//
// Signing in, drawn in glass and light (DSN-054) over the model of SUB-040:
//
// - [SignInChoice]: the moon, what an account is for in one line, the ways
//   in, and the way on without one. What went wrong last time stands over
//   the ways, which are the way to try again.
// - [SignInWaiting]: the browser is open. The confirmation code is the
//   largest thing on the page; a TV shows the QR code and the code side by
//   side.
//
// It is one moon: it travels between the two ([MoonFlight]).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart';
import '../widgets/k_panel.dart';
import '../widgets/qr_code.dart';
import 'account_backend.dart';
import 'account_controller.dart';
import 'sign_in_button.dart';
import 'sign_in_ways_until.dart';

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

  /// Takes the place of the moon at the side; the moon goes over the words.
  final Widget? aside;

  /// The words are more important here.
  final bool small;

  /// What the words and their buttons take under each other: the moon has
  /// the rest, so the ways in are in sight without scrolling.
  final double needs;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final insets = MediaQuery.paddingOf(context);
    final large = _large(context);
    return LayoutBuilder(
      builder: (context, box) {
        final beside = box.maxWidth >= 720 && box.maxWidth > box.maxHeight;
        final height = box.maxHeight;
        final Widget page;
        if (beside) {
          final side = math.min(height * .8, box.maxWidth * .36);
          page = Row(
            children: [
              Expanded(
                flex: 11,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (aside != null && height > 600) ...[
                      moon(large ? 90 : 132),
                      const SizedBox(height: 10),
                    ],
                    words(context, false),
                  ],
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
                  height * (large ? .16 : (small ? .2 : .36)),
                  height - needs,
                ),
                box.maxWidth * .68,
              )
              .clamp(84.0, 340.0);
          page = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              moon(side),
              SizedBox(height: side * .06),
              words(context, true),
              if (aside case final a? when box.maxWidth >= 600) ...[
                const SizedBox(height: 32),
                a,
              ],
            ],
          );
        }
        return SingleChildScrollView(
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
        );
      },
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.title, this.text, {required this.centred});

  final String title, text;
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
          child: Text(title, textAlign: align, style: theme.headlineLarge),
        ),
        const SizedBox(height: 10),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Text(
            text,
            textAlign: align,
            style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
          ),
        ),
      ],
    );
  }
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
    final ways = controller.signInWays;
    final first = ways.where((w) => w.ready).firstOrNull;
    return _MoonAndWords(
      moon: moon,
      needs: errorText == null ? 450 : 520,
      words: (context, centred) => Column(
        key: const ValueKey('account-signed-out'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: centred
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.start,
        children: [
          _Title(l.accountPageTitle, l.accountPageFor, centred: centred),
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
                for (final (i, w) in ways.indexed) ...[
                  // The line of the focus stands clear of its neighbour.
                  if (i > 0) SizedBox(height: d.isTv ? 18 : 12),
                  SignInButton(
                    key: switch (w.provider) {
                      AccountProvider.apple => const ValueKey(
                        'account-sign-in-apple',
                      ),
                      AccountProvider.google => const ValueKey(
                        'account-sign-in-google',
                      ),
                    },
                    way: w,
                    busy: openingWith == w.provider,
                    autofocus: d.isTv && identical(w, first),
                    onTap: controller.busy ? null : () => onSignIn(w.provider),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: d.isTv ? 20 : 18),
          Wrap(
            alignment: centred ? WrapAlignment.center : WrapAlignment.start,
            spacing: 8,
            runSpacing: 8,
            children: [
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

/// The two documents, quiet, last on the page.
class _Legal extends StatelessWidget {
  const _Legal({required this.centred});

  final bool centred;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Wrap(
      alignment: centred ? WrapAlignment.center : WrapAlignment.start,
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (key, label, spoken, url) in [
          (
            'account-terms',
            l.accountPageTerms,
            l.plusPaywallTerms,
            kPlusTermsUrl,
          ),
          (
            'account-privacy',
            l.accountPagePrivacy,
            l.plusPaywallPrivacy,
            kPrivacyPolicyUrl,
          ),
        ])
          FilterPill(
            key: ValueKey(key),
            selected: false,
            label: label,
            semanticLabel: spoken,
            onTap: () => unawaited(openExternalLink(Uri.parse(url))),
          ),
      ],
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
    return _MoonAndWords(
      moon: moon,
      small: true,
      aside:
          url == null ||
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
            code == null ? l.accountWaitingBrowser : l.accountPageCodeTitle,
            d.isTv
                ? l.accountPageByPhone
                : copyFirst
                ? l.accountPageCopyFirst
                : l.accountPageOpened,
            centred: centred,
          ),
          if (code != null) ...[
            SizedBox(height: d.isTv ? 16 : 24),
            _Code(code: code, onCopied: onCopied),
          ],
          // Nothing is waited for before the page was opened.
          if (!copyFirst || controller.reconnecting) ...[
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
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: KColors.textSecondary),
              ),
            ),
          ],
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
    return Semantics(
      key: const ValueKey('account-sign-in-status'),
      liveRegion: true,
      container: true,
      child: Text(
        away ? l.accountPageReconnecting : l.accountPageWaiting,
        textAlign: centred ? TextAlign.center : TextAlign.start,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: away ? KColors.statusProblem : KColors.textSecondary,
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QrCodeView(
          data: url.toString(),
          size: d.isTv ? (_large(context) ? 190 : 230) : 240,
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: d.isTv ? 300 : 240,
          child: Text(
            // The remote does not scroll a page of words: on a TV the note
            // is here, where there is room for it.
            d.isTv
                ? context.l10n.accountPageCodeSafety
                : context.l10n.accountPageQrHint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: KColors.textSecondary),
          ),
        ),
      ],
    );
  }
}
