// SPDX-License-Identifier: MPL-2.0
//
// «Удерживайте ОК — ещё действия» (DSN-073, docs/design/tv-mode.md 10.12):
// once an evening, after the remote has rested on a card, in the place of the
// short messages. It takes no focus and no key.

import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../services/preferences.dart';
import '../../widgets/focusable.dart' show KFocusable;
import '../parts/tv_parts.dart';
import '../tv_input_signal.dart';
import '../tv_root.dart';

class TvHoldHint extends StatefulWidget {
  const TvHoldHint({super.key, required this.child});

  final Widget child;

  /// How long the remote rests on a card before, and the hint stays.
  static const after = Duration(milliseconds: 1500);
  static const stays = Duration(seconds: 8);

  /// One evening: it does not come again sooner.
  static const evening = Duration(hours: 12);

  @override
  State<TvHoldHint> createState() => _TvHoldHintState();
}

class _TvHoldHintState extends State<TvHoldHint> {
  Timer? _wait, _gone;

  /// The root it was shown in; null: it is not on the screen.
  TvRootState? _shownIn;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocus);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocus);
    _wait?.cancel();
    _gone?.cancel();
    final root = _shownIn;
    _shownIn = null;
    // The tree is locked now.
    if (root != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (root.mounted) root.hide(TvSlot.notice);
      });
    }
    super.dispose();
  }

  /// The remote stands on something with a menu of its own.
  static bool get _onCard {
    final at = FocusManager.instance.primaryFocus?.context;
    return at != null &&
        at.mounted &&
        at.findAncestorWidgetOfExactType<KFocusable>()?.onContextMenu != null;
  }

  void _onFocus() {
    _wait?.cancel();
    if (!_onCard) return _hide();
    if (_shownIn == null) {
      _wait = Timer(TvHoldHint.after, () => unawaited(_show()));
    }
  }

  Future<void> _show() async {
    if (!mounted || TvInputSignal.instance.last == TvInputSource.pointer) {
      return;
    }
    final services = Services.read(context);
    if (!services.tvMode.hints.value) return;
    final prefs = services.preferences;
    final now = services.clock();
    final last = DateTime.tryParse(
      await prefs.read(Preferences.tvHoldHintAt) ?? '',
    );
    // A clock that went back does not silence it for good.
    if (last != null && now.difference(last).abs() < TvHoldHint.evening) return;
    if (!mounted || !_onCard) return;
    final root = TvRoot.maybeOf(context);
    if (root == null ||
        TvSlot.values.any(root.shows) ||
        !root.show(TvSlot.notice, (_) => const _Hint())) {
      return;
    }
    _shownIn = root;
    _gone = Timer(TvHoldHint.stays, _hide);
    await prefs.write(Preferences.tvHoldHintAt, now.toIso8601String());
  }

  void _hide() {
    _gone?.cancel();
    final root = _shownIn;
    _shownIn = null;
    if (root != null && root.mounted) root.hide(TvSlot.notice);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Under the bar, at the right: x 1320–1840 from y 156 of 1920×1080.
class _Hint extends StatelessWidget {
  const _Hint();

  @override
  Widget build(BuildContext context) {
    final words = context.l10n.tvHoldOkHint;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: EdgeInsets.only(top: tvPx(156), right: tvPx(80)),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: PaMotion.of(context).fast,
            builder: (_, t, child) => Opacity(opacity: t, child: child),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: tvPx(520)),
              child: TvGlass(
                key: const ValueKey('tv-hold-hint'),
                place: TvGlassPlace.panel,
                padding: EdgeInsets.all(tvPx(24)),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    words,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(fontSize: tvPx(29), color: TvColours.text),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
