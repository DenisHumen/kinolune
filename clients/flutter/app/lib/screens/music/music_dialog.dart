// SPDX-License-Identifier: MPL-2.0
//
// The small windows of the music section (DSN-054): a name to type, a list to
// pick from, the rules of a smart playlist. Its fields are matte capsules
// without floating labels.

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/focusable.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/k_window.dart';
import '../../widgets/long_press_menu.dart';
import '../../widgets/named_field.dart';

Future<T?> showMusicDialog<T>(BuildContext context, WidgetBuilder builder) =>
    showKDialog<T>(context: context, builder: builder);

/// A [KWindow] with one main action and «Cancel» beside it.
class MusicDialog extends StatelessWidget {
  const MusicDialog({
    super.key,
    required this.title,
    required this.child,
    required this.action,
    required this.onAction,
    this.actionKey,
    this.width = 420,
  });

  final String title;
  final Widget child;

  /// The one main button; «Cancel» stands beside it.
  final String action;
  final Key? actionKey;
  final VoidCallback onAction;
  final double width;

  @override
  Widget build(BuildContext context) {
    return KWindow(
      title: title,
      maxWidth: width,
      actions: [
        KButton(
          label: context.l10n.commonCancel,
          onPressed: () => Navigator.pop(context),
        ),
        KButton(
          key: actionKey,
          label: action,
          primary: true,
          onPressed: onAction,
        ),
      ],
      child: child,
    );
  }
}

/// A matte field with its name as the hint (and for screen readers while
/// something is typed).
class MusicField extends StatelessWidget {
  const MusicField({
    super.key,
    this.fieldKey,
    required this.name,
    this.hint,
    required this.controller,
    this.autofocus = false,
    this.number = false,
    this.onSubmitted,
  });

  final Key? fieldKey;
  final String name;

  /// Instead of [name] where the name stands beside the field.
  final String? hint;
  final TextEditingController controller;
  final bool autofocus;
  final bool number;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    OutlineInputBorder line(BorderSide side) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(22),
      borderSide: side,
    );
    final field = TextField(
      textCapitalization: TextCapitalization.sentences,
      key: fieldKey,
      controller: controller,
      autofocus: autofocus,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        isDense: true,
        hintText: hint ?? name,
        filled: true,
        fillColor: KColors.overlay(.1),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 18,
          vertical: 13,
        ),
        border: line(BorderSide.none),
        enabledBorder: line(BorderSide.none),
        focusedBorder: line(BorderSide(color: KColors.accentSoft, width: 2)),
      ),
    );
    if (hint != null) return Semantics(label: name, child: field);
    return NamedField(name: name, controller: controller, child: field);
  }
}

/// A matte capsule with the chosen value; it opens the glass menu of the
/// others.
class MusicPick<T> extends StatelessWidget {
  const MusicPick({
    super.key,
    required this.name,
    required this.value,
    required this.values,
    required this.label,
    required this.onChanged,
  });

  /// What is chosen, for screen readers.
  final String name;
  final T value;
  final List<T> values;
  final String Function(T value) label;
  final ValueChanged<T> onChanged;

  Future<void> _open(BuildContext context) async {
    final box = context.findRenderObject();
    // The value is wrapped: null means the menu was closed.
    final picked = await showLongPressMenu<(T,)>(
      context,
      label: name,
      anchor: box is RenderBox && box.hasSize
          ? box.localToGlobal(Offset.zero) & box.size
          : null,
      sections: [
        [
          for (final v in values)
            LongPressMenuAction<(T,)>(
              value: (v,),
              key: ValueKey('music-pick-$v'),
              icon: v == value ? Icons.check_rounded : null,
              label: label(v),
            ),
        ],
      ],
    );
    if (picked != null) onChanged(picked.$1);
  }

  @override
  Widget build(BuildContext context) => Builder(
    builder: (context) => KFocusable(
      onActivate: () => _open(context),
      focusScale: 1,
      radius: 999,
      light: false,
      semanticLabel: '$name: ${label(value)}',
      builder: (context, focused) {
        final fg = focused ? KColors.focusLabel : KColors.textPrimary;
        return AnimatedContainer(
          duration: KMotion.focus,
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.fromLTRB(16, 6, 10, 6),
          decoration: BoxDecoration(
            color: focused ? KColors.focusFill : KColors.overlay(.1),
            borderRadius: BorderRadius.circular(22),
          ),
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label(value),
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: fg),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.unfold_more_rounded,
                  size: 18,
                  color: fg.withValues(alpha: .7),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
