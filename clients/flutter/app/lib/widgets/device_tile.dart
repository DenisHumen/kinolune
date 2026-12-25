// SPDX-License-Identifier: MPL-2.0
//
// A device to choose or to do something with (DSN-054): the drawn thing
// ([DeviceArt]), its name, one quiet line. No box round it: in focus the
// thing itself is lit, with the same line of light as a poster or a button,
// and the words under it are white. Three dots after the name say that a
// press opens what can be done.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../theme/kinolune_theme.dart';
import 'focusable.dart';
import 'thing_row.dart' show rowDetailStyle;
import 'whole_words.dart';

class DeviceTile extends StatefulWidget {
  const DeviceTile({
    super.key,
    required this.art,
    required this.name,
    required this.status,
    this.statusKey,
    this.statusColor,
    this.onPress,
    this.menu = false,
    this.toggled,
    this.autofocus = false,
    this.dim = false,
  });

  /// Draws the device; [focus]: the remote or the keyboard is on it.
  final Widget Function(BuildContext context, bool focus) art;
  final String name;
  final String status;
  final Key? statusKey;
  final Color? statusColor;

  /// Null: there is nothing to do with it.
  final void Function(BuildContext at)? onPress;

  /// [onPress] opens a menu.
  final bool menu;
  final bool? toggled;
  final bool autofocus;

  /// It cannot be chosen.
  final bool dim;

  @override
  State<DeviceTile> createState() => _DeviceTileState();
}

class _DeviceTileState extends State<DeviceTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final DeviceTile(:name, :status, :menu, :dim) = widget;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final motion = PaMotion.of(context);
    final press = widget.onPress;
    return KFocusable(
      autofocus: widget.autofocus,
      focusable: press != null,
      onFocusChange: (v) => setState(() => _focused = v),
      onActivate: press == null ? null : () => press(context),
      onContextMenu: press == null || !menu ? null : (_) => press(context),
      toggled: widget.toggled,
      focusScale: d.isTv ? 1.06 : 1.03,
      radius: d.cardRadius,
      light: false,
      shadow: false,
      // The device has the line of light, not the air round it.
      frame: false,
      semanticLabel: '$name, $status',
      builder: (context, active) {
        final focus =
            _focused && !d.isPhone && (d.isTv || KFocusLook.of(context));
        return Padding(
          padding: const EdgeInsets.fromLTRB(6, 16, 6, 10),
          child: ExcludeSemantics(
            child: AnimatedOpacity(
              duration: motion.fast,
              opacity: dim ? .5 : 1,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedSlide(
                    // It rises a little towards the one who looks at it.
                    offset: Offset(
                      0,
                      active && !motion.reduceMotion ? -.03 : 0,
                    ),
                    duration: motion.fast,
                    child: widget.art(context, focus),
                  ),
                  const SizedBox(height: 14),
                  WholeWords(
                    name,
                    textAlign: TextAlign.center,
                    style: theme.titleMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    key: widget.statusKey,
                    textAlign: TextAlign.center,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: rowDetailStyle(context)?.copyWith(
                      color:
                          widget.statusColor ??
                          (focus ? KColors.textPrimary : null),
                    ),
                  ),
                  if (menu && press != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.more_horiz_rounded,
                        size: 20,
                        // On a TV only where the remote is.
                        color: active
                            ? KColors.textPrimary
                            : KColors.textTertiary.withValues(
                                alpha: d.isTv ? 0 : null,
                              ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
