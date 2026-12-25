// SPDX-License-Identifier: MPL-2.0
//
// Whatever the app says by itself (DSN-054): a new film, a stream that went
// on air, «Continue here», an update. One form for all of them: a capsule of
// glass with a picture or a sign, one line and a quiet second one, and at
// most one action at its end. It opens into more on touch, under the pointer
// and with the focus of the remote: the same glass grows downwards.
//
// - [NoticeCapsule]: the form.
// - [NoticeSign]: a sign in the place of the picture.
// - [NoticeButton]: the small action at the end.
// - [NoticeStackEdge]: a hint of the notices that wait behind this one.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../theme/kinolune_theme.dart';
import 'focusable.dart';

/// How wide a notice is in the corner of a wide window.
const kNoticeWidth = 400.0;

class NoticeCapsule extends StatelessWidget {
  const NoticeCapsule({
    super.key,
    this.glassKey,
    required this.leading,
    required this.title,
    this.titleKey,
    this.detail,
    this.detailKey,
    this.actions = const [],
    this.onTap,
    this.tapKey,
    this.open = false,
    this.below,
    this.titleLines = 1,
    this.detailLines = 1,
  });

  final Key? glassKey;

  /// 44 on every side: a picture with small corners or a [NoticeSign].
  final Widget leading;
  final String title;
  final Key? titleKey;
  final String? detail;
  final Key? detailKey;

  /// [NoticeButton]s, and a round cross at the very end.
  final List<Widget> actions;
  final VoidCallback? onTap;
  final Key? tapKey;

  /// [below] is there.
  final bool open;
  final Widget? below;
  final int titleLines;
  final int detailLines;

  static const _radius = 30.0;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final motion = PaMotion.of(context);
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: Row(
        children: [
          SizedBox.square(dimension: 44, child: leading),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  key: titleKey,
                  maxLines: open || large ? titleLines + 2 : titleLines,
                  overflow: TextOverflow.ellipsis,
                  style: theme.titleSmall?.copyWith(
                    fontSize: d.isTv ? 16 : 15,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -.2,
                  ),
                ),
                if (detail case final words? when words.isNotEmpty)
                  Text(
                    words,
                    key: detailKey,
                    maxLines: open || large ? detailLines + 2 : detailLines,
                    overflow: TextOverflow.ellipsis,
                    style: theme.bodySmall?.copyWith(
                      fontSize: d.isTv ? 14 : 13,
                      height: 1.3,
                      color: KColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          for (final a in actions) ...[const SizedBox(width: 6), a],
        ],
      ),
    );
    return PaGlass(
      key: glassKey,
      level: PaGlassLevel.thick,
      borderRadius: BorderRadius.circular(_radius),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(_radius),
        clipBehavior: Clip.antiAlias,
        child: AnimatedSize(
          duration: motion.normal,
          curve: motion.emphasized,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (onTap == null)
                head
              else
                InkWell(
                  key: tapKey,
                  onTap: onTap,
                  // The words are read by themselves, the action has its
                  // own name; the remote goes to the buttons.
                  canRequestFocus: false,
                  child: head,
                ),
              if (open) ?below,
            ],
          ),
        ),
      ),
    );
  }
}

/// A sign where a notice has no picture.
class NoticeSign extends StatelessWidget {
  const NoticeSign(this.icon, {super.key, this.tone, this.busy, this.progress});

  final IconData icon;

  /// Colour of the sign where the state has one.
  final Color? tone;

  /// The ring runs round it; null: no ring.
  final bool? busy;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final glyph = Icon(icon, size: 22, color: tone ?? KColors.onArt);
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: busy == null ? KColors.overlay(.12) : KColors.lens,
        ),
        child: busy == null
            ? Center(child: glyph)
            : PaMoonRing(
                busy: busy! && progress == null,
                progress: progress,
                inset: 3,
                child: Center(child: glyph),
              ),
      ),
    );
  }
}

/// The small action of a notice. [main]: the white one.
class NoticeButton extends StatelessWidget {
  const NoticeButton({
    super.key,
    this.label,
    this.icon,
    required this.name,
    required this.onPressed,
    this.main = false,
    this.focusNode,
  }) : assert(label != null || icon != null);

  /// A cross: closes the notice.
  const NoticeButton.close({
    super.key,
    required this.name,
    required this.onPressed,
    this.focusNode,
  }) : label = null,
       icon = Icons.close_rounded,
       main = false;

  final String? label;
  final IconData? icon;

  /// For screen readers.
  final String name;
  final VoidCallback? onPressed;
  final bool main;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final words = label;
    return KFocusable(
      focusNode: focusNode,
      focusable: onPressed != null,
      onActivate: onPressed,
      radius: 999,
      focusScale: 1,
      light: false,
      shadow: false,
      semanticLabel: name,
      builder: (context, active) {
        final white = d.isTv ? active : main;
        final fg = white ? KColors.focusLabel : KColors.onArt;
        return AnimatedContainer(
          duration: PaMotion.of(context).duration(KMotion.focus),
          constraints: BoxConstraints(
            minHeight: 40,
            minWidth: 40,
            maxWidth: MediaQuery.sizeOf(context).width * .42,
          ),
          padding: words == null
              ? const EdgeInsets.all(8)
              : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: white
                ? KColors.focusFill
                : KColors.onArt.withValues(
                    alpha: active ? .24 : (words == null ? 0 : .14),
                  ),
          ),
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon case final i?)
                  Icon(
                    i,
                    size: 20,
                    color: words == null && !white ? KColors.textSecondary : fg,
                  ),
                if (icon != null && words != null) const SizedBox(width: 6),
                if (words != null)
                  Flexible(
                    child: Text(
                      words,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(color: fg, height: 1.15),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The lower edge of the notice that waits behind this one.
class NoticeStackEdge extends StatelessWidget {
  const NoticeStackEdge({
    super.key,
    required this.more,
    required this.label,
    required this.child,
  });

  /// How many wait.
  final int more;

  /// The same in words, for screen readers.
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => more <= 0
      ? child
      : Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            child,
            Semantics(
              label: label,
              child: Container(
                height: 7,
                margin: const EdgeInsets.symmetric(horizontal: 26),
                decoration: BoxDecoration(
                  color: KColors.lens.withValues(alpha: .72),
                  borderRadius: const BorderRadius.vertical(
                    bottom: Radius.circular(12),
                  ),
                  border: Border(
                    bottom: BorderSide(color: KColors.overlay(.22)),
                  ),
                ),
              ),
            ),
          ],
        );
}
