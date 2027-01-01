// SPDX-License-Identifier: MPL-2.0
//
// The PIN pad (UI-015): ten digits, erase and OK on a 3×4 grid that the TV
// remote walks with the D-pad (OK on a key presses it), plus the number
// keys of a keyboard or remote, Backspace and Enter. After too many wrong
// PINs it shows the wait of the shared [PinAttemptLimiter] and takes no
// input until it is over.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'pin_limiter.dart';
import 'profile_controller.dart' show PinCheck;
import '../widgets/k_overlays.dart';

/// `m:ss` of a wait.
String formatPinWait(Duration d) {
  final s = (d.inMilliseconds / 1000).ceil();
  final m = s ~/ 60;
  return '$m:${(s % 60).toString().padLeft(2, '0')}';
}

final _digitKeys = <LogicalKeyboardKey, String>{
  LogicalKeyboardKey.digit0: '0',
  LogicalKeyboardKey.digit1: '1',
  LogicalKeyboardKey.digit2: '2',
  LogicalKeyboardKey.digit3: '3',
  LogicalKeyboardKey.digit4: '4',
  LogicalKeyboardKey.digit5: '5',
  LogicalKeyboardKey.digit6: '6',
  LogicalKeyboardKey.digit7: '7',
  LogicalKeyboardKey.digit8: '8',
  LogicalKeyboardKey.digit9: '9',
  LogicalKeyboardKey.numpad0: '0',
  LogicalKeyboardKey.numpad1: '1',
  LogicalKeyboardKey.numpad2: '2',
  LogicalKeyboardKey.numpad3: '3',
  LogicalKeyboardKey.numpad4: '4',
  LogicalKeyboardKey.numpad5: '5',
  LogicalKeyboardKey.numpad6: '6',
  LogicalKeyboardKey.numpad7: '7',
  LogicalKeyboardKey.numpad8: '8',
  LogicalKeyboardKey.numpad9: '9',
};

/// Scrolls a [PinPad] when it is taller than the place for it, and tells it
/// how much there is: on a TV with a large interface the keys get smaller, so
/// that all four rows are in view (BUG-257).
class PinPadScroll extends StatelessWidget {
  const PinPadScroll({super.key, required this.padding, required this.child});

  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _PinRoom(
      size: padding.deflateSize(constraints.biggest),
      child: SingleChildScrollView(padding: padding, child: child),
    ),
  );
}

class _PinRoom extends InheritedWidget {
  const _PinRoom({required this.size, required super.child});

  final Size size;

  static Size? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PinRoom>()?.size;

  @override
  bool updateShouldNotify(_PinRoom old) => size != old.size;
}

class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.title,
    required this.onSubmit,
    this.subtitle,
    this.head,
    this.limiter,
    this.onCancel,
    this.wrongMessage,
    this.initialError,
    this.autofocus = true,
    this.minLength = 4,
    this.maxLength = 8,
  });

  final String title;
  final String? subtitle;

  /// Whose PIN it is, over the title: a person's disc. A lock without it.
  final Widget? head;

  /// Checks the PIN. On [PinCheck.ok] the caller moves on; the pad clears.
  final Future<PinCheck> Function(String pin) onSubmit;

  /// Shows its wait and blocks input while it lasts.
  final PinAttemptLimiter? limiter;

  /// Shows a Cancel key under the pad.
  final VoidCallback? onCancel;

  /// Shown for [PinCheck.wrong]; default "Wrong PIN".
  final String? wrongMessage;

  /// An error to show from the start (the previous step failed).
  final String? initialError;

  final bool autofocus;
  final int minLength;
  final int maxLength;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> with SingleTickerProviderStateMixin {
  String _pin = '';
  late String? _error = widget.initialError;
  bool _busy = false;

  /// The last input came from a keyboard: Enter submits (on a remote OK
  /// presses the focused key instead).
  bool _typed = false;
  Timer? _tick;

  /// «No»: the dots shake their head once.
  late final _no = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
    value: 1,
  );

  /// The "1" key: focused when the pad appears ([PinPad.autofocus]), also
  /// when another part of the screen held the focus before.
  final _firstKey = FocusNode(debugLabel: 'pin-key-1');

  @override
  void initState() {
    super.initState();
    widget.limiter?.addListener(_onLimiter);
    _onLimiter();
  }

  /// Whether the pad is on screen (not in a hidden section of the shell).
  bool _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Hidden sections of the shell (IndexedStack) take no focus; the pad
    // focuses "1" each time it comes on screen.
    // Nor does a pad that App Lock covers: it waits, still, until the app is
    // open again (BUG-732).
    final shown =
        Visibility.of(context) && TickerMode.valuesOf(context).enabled;
    if (shown && !_shown && widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _firstKey.requestFocus();
      });
    }
    _shown = shown;
  }

  @override
  void didUpdateWidget(PinPad old) {
    super.didUpdateWidget(old);
    if (old.limiter != widget.limiter) {
      old.limiter?.removeListener(_onLimiter);
      widget.limiter?.addListener(_onLimiter);
      _onLimiter();
    }
  }

  @override
  void dispose() {
    widget.limiter?.removeListener(_onLimiter);
    _tick?.cancel();
    _firstKey.dispose();
    _no.dispose();
    super.dispose();
  }

  bool get _locked => widget.limiter?.locked ?? false;

  void _onLimiter() {
    if (_locked) {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (!_locked) {
          _tick?.cancel();
          _tick = null;
        }
        setState(() {});
      });
    }
    if (mounted) setState(() {});
  }

  void _add(String digit) {
    if (_busy || _locked || _pin.length >= widget.maxLength) return;
    setState(() {
      _pin += digit;
      _error = null;
    });
  }

  void _erase() {
    if (_busy || _pin.isEmpty) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (_busy || _locked) return;
    final l = context.l10n;
    if (_pin.length < widget.minLength) {
      setState(() => _error = l.profilesPinTooShort(widget.minLength));
      return;
    }
    setState(() => _busy = true);
    final r = await widget.onSubmit(_pin);
    if (!mounted) return;
    final limiter = widget.limiter;
    setState(() {
      _busy = false;
      _pin = '';
      _error = switch (r) {
        PinCheck.ok => null,
        PinCheck.locked => null,
        PinCheck.wrong =>
          limiter != null &&
                  !limiter.locked &&
                  limiter.attemptsBeforeWait <= 2 &&
                  limiter.attemptsBeforeWait > 0
              ? l.profilesPinWrongLeft(limiter.attemptsBeforeWait)
              : (widget.wrongMessage ?? l.profilesPinWrong),
      };
    });
    if (r != PinCheck.ok && !PaMotion.of(context).reduceMotion) {
      unawaited(_no.forward(from: 0));
    }
    _onLimiter();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final digit = _digitKeys[e.logicalKey];
    if (digit != null) {
      _typed = true;
      _add(digit);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.backspace ||
        e.logicalKey == LogicalKeyboardKey.delete) {
      _typed = true;
      _erase();
      return KeyEventResult.handled;
    }
    if (_typed &&
        (e.logicalKey == LogicalKeyboardKey.enter ||
            e.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      unawaited(_submit());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _press(VoidCallback f) {
    // The focused key takes Enter as "press"; after digits typed on a
    // keyboard Enter means "done" instead (D-pad OK is `select`).
    final keys = HardwareKeyboard.instance;
    if (_typed &&
        (keys.isLogicalKeyPressed(LogicalKeyboardKey.enter) ||
            keys.isLogicalKeyPressed(LogicalKeyboardKey.numpadEnter))) {
      unawaited(_submit());
      return;
    }
    _typed = false;
    f();
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) => _build(context, box.maxWidth));

  Widget _build(BuildContext context, double width) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final height = MediaQuery.sizeOf(context).height;
    // Low and wide (a TV, a phone on its side): the words beside the keys,
    // nothing to scroll.
    final beside = height < 620 && width >= 520;
    final gap = d.isTv ? 12.0 : 14.0;
    final room = switch (_PinRoom.of(context)?.height) {
      final h? when h.isFinite => h,
      _ => height - 100,
    };
    // As large as the hand and the window like it, never under a fingertip.
    final keySize = math
        .min(
          d.isTv ? 68.0 : (d.isPhone ? 76.0 : 64.0),
          math.min(
            (width - 2 * gap) / 3,
            (room - (beside ? 0 : 250)) / 4 - gap,
          ),
        )
        // BUG-257: a TV with a large interface has little room, and a remote
        // needs no fingertip: all four rows are in view.
        .clamp(d.isTv ? 32.0 : 48.0, 76.0);
    final locked = _locked;
    final remaining = widget.limiter?.remaining ?? Duration.zero;
    final status = locked
        ? l.profilesPinLockedOut(formatPinWait(remaining))
        : _error;

    Widget key(
      String id, {
      String? label,
      IconData? icon,
      VoidCallback? onTap,
    }) => _PinKey(
      key: ValueKey('pin-key-$id'),
      size: keySize,
      label: label,
      icon: icon,
      semanticLabel: switch (id) {
        'back' => l.profilesPinErase,
        'ok' => l.profilesPinOk,
        _ => id,
      },
      focusNode: id == '1' ? _firstKey : null,
      onTap: onTap == null || locked || _busy ? null : () => _press(onTap),
    );

    Widget row(List<Widget> keys) => Padding(
      padding: EdgeInsets.only(bottom: gap),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, k) in keys.indexed) ...[
            if (i > 0) SizedBox(width: gap),
            k,
          ],
        ],
      ),
    );

    Widget digit(String n) => key(n, label: n, onTap: () => _add(n));

    final dots = AnimatedBuilder(
      animation: _no,
      builder: (context, child) => Transform.translate(
        offset: Offset(
          math.sin(_no.value * math.pi * 5) * 10 * (1 - _no.value),
          0,
        ),
        child: child,
      ),
      child: Row(
        key: const ValueKey('pin-dots'),
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < math.max(4, _pin.length); i++)
            _PinDot(full: i < _pin.length),
        ],
      ),
    );

    List<Widget> words({required bool centred}) {
      final align = centred ? TextAlign.center : TextAlign.start;
      return [
        widget.head ??
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: KColors.overlay(.08),
              ),
              child: Icon(
                Icons.lock_outline_rounded,
                size: 26,
                color: KColors.textPrimary,
              ),
            ),
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(
            widget.title,
            textAlign: align,
            style: theme.textTheme.headlineSmall,
          ),
        ),
        if (widget.subtitle != null) ...[
          const SizedBox(height: 6),
          Text(
            widget.subtitle!,
            textAlign: align,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
        ],
        SizedBox(height: d.isTv ? 18 : 22),
        Semantics(
          label: l.profilesPinEntered(_pin.length),
          child: ExcludeSemantics(
            // The first dot stands where the words begin.
            child: Transform.translate(
              offset: Offset(centred ? 0 : -7, 0),
              child: dots,
            ),
          ),
        ),
        const SizedBox(height: 8),
        // The pad does not jump when something is said here; large text
        // takes what it needs.
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: status == null
              ? null
              : Text(
                  status,
                  key: ValueKey(locked ? 'pin-locked' : 'pin-error'),
                  textAlign: align,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: KColors.statusWarning,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
        ),
      ];
    }

    final keys = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row([digit('1'), digit('2'), digit('3')]),
        row([digit('4'), digit('5'), digit('6')]),
        row([digit('7'), digit('8'), digit('9')]),
        row([
          key('back', icon: Icons.backspace_outlined, onTap: _erase),
          digit('0'),
          key(
            'ok',
            icon: Icons.check_rounded,
            onTap: () => unawaited(_submit()),
          ),
        ]),
      ],
    );
    final cancel = widget.onCancel == null
        ? null
        : KButton(
            key: const ValueKey('pin-cancel'),
            label: l.commonCancel,
            onPressed: widget.onCancel,
          );

    // Not focusable itself: it only hears the keys of the pad's keys.
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: FocusTraversalGroup(
        child: Builder(
          builder: (context) {
            if (beside) {
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 250,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ...words(centred: false),
                        if (cancel != null) ...[
                          const SizedBox(height: 8),
                          cancel,
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 36),
                  keys,
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...words(centred: true),
                const SizedBox(height: 8),
                keys,
                if (cancel != null) ...[const SizedBox(height: 4), cancel],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// A place for a digit: it fills on a spring.
class _PinDot extends StatelessWidget {
  const _PinDot({required this.full});

  final bool full;

  @override
  Widget build(BuildContext context) {
    final still = PaMotion.of(context).reduceMotion;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 7),
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: KColors.textSecondary, width: 1.5),
      ),
      child: AnimatedScale(
        scale: full ? 1.25 : 0,
        duration: still ? Duration.zero : const Duration(milliseconds: 260),
        curve: full ? Curves.easeOutBack : Curves.easeOut,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: KColors.textPrimary,
          ),
        ),
      ),
    );
  }
}

class _PinKey extends StatelessWidget {
  const _PinKey({
    super.key,
    required this.size,
    required this.semanticLabel,
    this.label,
    this.icon,
    this.onTap,
    this.focusNode,
  });

  final double size;
  final String? label;
  final IconData? icon;
  final String semanticLabel;
  final VoidCallback? onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = onTap != null;
    return KFocusable(
      onActivate: onTap,
      focusNode: focusNode,
      radius: 999,
      light: false,
      focusScale: 1.08,
      semanticLabel: semanticLabel,
      builder: (context, focused) {
        final fg = focused
            ? KColors.focusLabel
            : (enabled ? KColors.textPrimary : KColors.textTertiary);
        return AnimatedContainer(
          duration: KMotion.focus,
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: focused ? KColors.focusFill : KColors.overlay(.09),
          ),
          child: label != null
              // BUG-324: the key has its name, the digit would double it.
              ? ExcludeSemantics(
                  child: Text(
                    label!,
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.4),
                    style: theme.textTheme.headlineMedium?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                )
              : Icon(icon, color: fg, size: size * .4),
        );
      },
    );
  }
}

/// Asks for a PIN in a dialog until [check] says ok (true) or the user
/// cancels (false).
Future<bool> showPinDialog(
  BuildContext context, {
  required String title,
  String? subtitle,
  Widget? head,
  required Future<PinCheck> Function(String pin) check,
  PinAttemptLimiter? limiter,
}) async {
  final ok = await showKDialog<bool>(
    context: context,
    builder: (c) => _PinDialog(
      child: PinPad(
        key: const ValueKey('pin-dialog'),
        title: title,
        subtitle: subtitle,
        head: head,
        limiter: limiter,
        onCancel: () => Navigator.pop(c, false),
        onSubmit: (pin) async {
          final r = await check(pin);
          if (r == PinCheck.ok && c.mounted) _closePad(c);
          return r;
        },
      ),
    ),
  );
  return ok ?? false;
}

/// Closes the pad of [c] and nothing else. BUG-267: the check may switch the
/// profile, and a link or a tap that waited for it opens its page above the
/// pad before the check returns.
void _closePad(BuildContext c) {
  final pad = ModalRoute.of(c);
  if (pad == null || !pad.isActive) return;
  if (pad.isCurrent) {
    Navigator.pop(c, true);
  } else {
    Navigator.of(c).removeRoute(pad, true);
  }
}

/// Asks for a new PIN twice; null if cancelled.
Future<String?> showNewPinDialog(
  BuildContext context, {
  required String title,
  String? subtitle,
}) => showKDialog<String>(
  context: context,
  builder: (c) => _PinDialog(
    child: _NewPin(title: title, subtitle: subtitle),
  ),
);

class _NewPin extends StatefulWidget {
  const _NewPin({required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  State<_NewPin> createState() => _NewPinState();
}

class _NewPinState extends State<_NewPin> {
  String? _first;
  bool _mismatch = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final first = _first;
    return PinPad(
      key: ValueKey(
        first == null
            ? 'pin-new-${_mismatch ? 'again' : 'first'}'
            : 'pin-confirm',
      ),
      title: first == null ? widget.title : l.profilesPinConfirm,
      subtitle: first == null
          ? (widget.subtitle ?? l.profilesPinNewHint)
          : null,
      initialError: _mismatch && first == null ? l.profilesPinMismatch : null,
      onCancel: () => Navigator.pop(context),
      onSubmit: (pin) async {
        if (first == null) {
          setState(() => _first = pin);
          return PinCheck.ok;
        }
        if (pin != first) {
          setState(() {
            _first = null;
            _mismatch = true;
          });
          return PinCheck.wrong;
        }
        Navigator.pop(context, pin);
        return PinCheck.ok;
      },
    );
  }
}

class _PinDialog extends StatelessWidget {
  const _PinDialog({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(20),
    child: PinPadScroll(
      padding: const EdgeInsets.fromLTRB(28, 28, 28, 20),
      child: child,
    ),
  );
}
