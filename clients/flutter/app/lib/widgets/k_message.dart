// SPDX-License-Identifier: MPL-2.0
//
// A short message (DSN-054): «Files copied», «Removed · Undo». One form in
// the whole app: a small dark capsule as wide as its words, in the middle
// over the bar, with the thin line of light of the glass. Its one action
// stands at its end, always at the same place.
//
// The call sites keep ScaffoldMessenger and SnackBar: [KMessenger] stands
// once over the app's navigator and dresses every message they show. It has
// a body of its own and no lens: a message fades, and a lens inside a fading
// layer has nothing behind it.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;

import '../notices/in_app_notices.dart';
import '../shell/app_shell.dart' show AppShellState;
import '../theme/kinolune_theme.dart';
import 'focusable.dart';
import 'k_overlays.dart' show watchTouches;

/// How wide a message grows before it takes a second line.
const kMessageWidth = 520.0;

/// How long the action of a message waits in the quick menu of a TV: the way
/// there takes a remote longer than the message stays.
const kTvActionWaits = Duration(minutes: 1);

class KMessenger extends ScaffoldMessenger {
  const KMessenger({super.key, this.tv, required super.child});

  /// Of a TV: where a message with an action goes. A remote does not come to
  /// a button over the page (BUG-687), so the message is read like any other
  /// there and the action waits in «Notifications» of the quick menu.
  final InAppNotices? tv;

  @override
  ScaffoldMessengerState createState() => _KMessengerState();
}

class _KMessengerState extends ScaffoldMessengerState {
  @override
  void initState() {
    super.initState();
    watchTouches();
  }

  /// The id of the message whose action waits in the quick menu.
  String? _waits;
  static int _count = 0;

  /// What the page waits for, unseen: the words are said by [_toTv]'s notice,
  /// and the page hears from this one that the action was taken or is gone.
  static SnackBar _unseen(SnackBar of) => SnackBar(
    key: of.key,
    content: const ExcludeSemantics(child: SizedBox.shrink()),
    backgroundColor: Colors.transparent,
    elevation: 0,
    padding: EdgeInsets.zero,
    shape: const RoundedRectangleBorder(),
    behavior: SnackBarBehavior.floating,
    hitTestBehavior: HitTestBehavior.deferToChild,
    duration: kTvActionWaits,
    persist: false,
  );

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> _toTv(
    InAppNotices notices,
    SnackBar message,
    String words,
    SnackBarAction action,
  ) {
    final id = 'message-${_count++}';
    final shown = super.showSnackBar(_unseen(message));
    _waits = id;
    notices.post(
      InAppNotice(
        id: id,
        kind: InAppNoticeKind.message,
        title: (_) => words,
        body: (l) => l.tvMessageAction(action.label),
        actionLabel: (_) => action.label,
        onAction: (_) {
          if (!mounted || _waits != id) return;
          action.onPressed();
          hideCurrentSnackBar(reason: SnackBarClosedReason.action);
        },
      ),
    );
    message.onVisible?.call();
    unawaited(
      shown.closed.whenComplete(() {
        if (_waits == id) _waits = null;
        notices.remove(id);
      }),
    );
    return shown;
  }

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) {
    // The unseen one would hold the next message back.
    if (_waits != null) hideCurrentSnackBar();
    // In the player there is no quick menu one press away.
    if ((widget as KMessenger).tv case final notices?
        when !PlayerScreen.anyOpen.value) {
      if ((snackBar.action, snackBar.content) case (
        final action?,
        Text(data: final words?),
      )) {
        return _toTv(notices, snackBar, words, action);
      }
    }
    return super.showSnackBar(
      dressMessage(context, snackBar),
      snackBarAnimationStyle: snackBarAnimationStyle,
    );
  }
}

/// [message] as the capsule of the app; the words, the action, the time and
/// what happens afterwards stay as they were.
SnackBar dressMessage(BuildContext context, SnackBar message) {
  if (message.content is KMessage) return message;
  return SnackBar(
    key: message.key,
    content: KMessage(action: message.action, child: message.content),
    backgroundColor: Colors.transparent,
    elevation: 0,
    padding: EdgeInsets.zero,
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    shape: const RoundedRectangleBorder(),
    clipBehavior: Clip.none,
    behavior: SnackBarBehavior.floating,
    // Beside a small capsule the page goes on to work.
    hitTestBehavior: HitTestBehavior.deferToChild,
    duration: message.duration,
    persist: message.persist,
    onVisible: message.onVisible,
    dismissDirection: message.dismissDirection ?? DismissDirection.down,
  );
}

/// The capsule itself.
class KMessage extends StatelessWidget {
  const KMessage({super.key, this.action, required this.child});

  final SnackBarAction? action;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final act = action;
    final radius = d.isTv ? 28.0 : 24.0;
    final capsule = Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: kMessageWidth * (d.isTv ? 1.1 : 1),
          minHeight: 2 * radius,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: KColors.lens.withValues(alpha: .94),
            borderRadius: BorderRadius.circular(radius),
            boxShadow: [
              BoxShadow(
                color: KColors.sunken.withValues(alpha: .5),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: PaSpectralEdge(
            radius: radius,
            light: PaEdgeLight.quiet,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                22,
                10,
                act == null ? 22 : 8,
                10,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: DefaultTextStyle.merge(
                      style: theme.bodyMedium?.copyWith(
                        color: KColors.onArt,
                        fontWeight: FontWeight.w500,
                        height: 1.3,
                      ),
                      child: child,
                    ),
                  ),
                  if (act != null) ...[
                    const SizedBox(width: 12),
                    _Action(key: act.key, action: act),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!d.isTv) return capsule;
    // A TV may cut the edge of its picture off; over the mini player there is
    // no edge.
    final mini = context.findAncestorStateOfType<AppShellState>()?.miniHeight;
    Widget clear(double? mini) => Padding(
      padding: EdgeInsets.only(bottom: (mini ?? 0) > 0 ? 0 : 22),
      child: capsule,
    );
    return mini == null
        ? clear(0)
        : ValueListenableBuilder(
            valueListenable: mini,
            builder: (_, height, _) => clear(height),
          );
  }
}

/// What the message offers: works once, then the message goes.
class _Action extends StatefulWidget {
  const _Action({super.key, required this.action});

  final SnackBarAction action;

  @override
  State<_Action> createState() => _ActionState();
}

class _ActionState extends State<_Action> {
  bool _done = false;

  void _press() {
    if (_done) return;
    _done = true;
    widget.action.onPressed();
    ScaffoldMessenger.of(context)
        .hideCurrentSnackBar(reason: SnackBarClosedReason.action);
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return KFocusable(
      onActivate: _press,
      radius: 999,
      focusScale: 1,
      light: false,
      shadow: false,
      frame: !d.isTv,
      semanticLabel: widget.action.label,
      builder: (context, active) {
        final plate = active && d.isTv;
        return Container(
          constraints: const BoxConstraints(minHeight: 32),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: plate
                ? KColors.focusFill
                : KColors.onArt.withValues(alpha: active ? .24 : .14),
          ),
          child: ExcludeSemantics(
            child: Text(
              widget.action.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge
                  ?.copyWith(color: plate ? KColors.focusLabel : KColors.onArt),
            ),
          ),
        );
      },
    );
  }
}
