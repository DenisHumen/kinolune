// SPDX-License-Identifier: MPL-2.0
//
// What both lists of files share (DSN-054): the folders of a source as the
// library sees them and the files of a source one may write to. The path
// over the list, the sign or the still of an entry.

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/thing_row.dart';

/// A folder on the way to where one is.
typedef PathStep = ({String name, String path});

/// The steps from [rootName] down to [dir].
List<PathStep> pathSteps(String rootName, String dir, {String root = ''}) {
  final rest = dir.length > root.length
      ? dir.substring(root.isEmpty ? 0 : root.length + 1).split('/')
      : const <String>[];
  final out = <PathStep>[(name: rootName, path: root)];
  var at = root;
  for (final p in rest) {
    at = at.isEmpty ? p : '$at/$p';
    out.add((name: p, path: at));
  }
  return out;
}

/// The way down to a folder as one line of words: a press goes back up to
/// any of them. [T] can be dropped on them where [onDrop] takes it.
class PathLine<T extends Object> extends StatelessWidget {
  const PathLine({
    super.key,
    required this.steps,
    required this.onGo,
    required this.keyOf,
    this.sign,
    this.onDrop,
    this.takes,
  });

  final List<PathStep> steps;
  final ValueChanged<String> onGo;
  final Key Function(String path) keyOf;

  /// Before the first step: the glyph of the source.
  final Widget? sign;
  final void Function(T thing, String path)? onDrop;

  /// Whether [T] may be dropped on the folder; by default it may.
  final bool Function(T thing, String path)? takes;

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      // The step one stands on is in sight, whatever the depth.
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        reverse: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, s) in steps.indexed) ...[
              if (i > 0)
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: KColors.textTertiary,
                ),
              _step(context, i, s),
            ],
          ],
        ),
      ),
    ),
  );

  Widget _step(BuildContext context, int i, PathStep s) {
    final here = i == steps.length - 1;
    Widget word({bool lit = false}) => KFocusable(
      key: keyOf(s.path),
      onActivate: here ? null : () => onGo(s.path),
      focusable: !here,
      radius: 10,
      light: false,
      focusScale: 1,
      semanticLabel: s.name,
      builder: (context, active) {
        final plate = active && !here && KDensity.of(context).isTv;
        final ink = plate
            ? KColors.focusLabel
            : here
            ? KColors.textPrimary
            : KColors.textSecondary;
        return Container(
          padding: EdgeInsets.fromLTRB(i == 0 ? 0 : 6, 5, 6, 5),
          constraints: const BoxConstraints(maxWidth: 280),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: plate
                ? KColors.focusFill
                : KColors.overlay(
                    lit
                        ? .2
                        : active && !here
                        ? .09
                        : 0,
                  ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (i == 0 && sign != null) ...[
                if (plate) const SizedBox(width: 6),
                IconTheme.merge(
                  data: IconThemeData(size: 17, color: ink),
                  child: sign!,
                ),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: ExcludeSemantics(
                  child: Text(
                    s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: ink,
                      fontWeight: here ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
    final drop = onDrop;
    if (drop == null || here) return word();
    return DragTarget<T>(
      onWillAcceptWithDetails: (d) => takes?.call(d.data, s.path) ?? true,
      onAcceptWithDetails: (d) => drop(d.data, s.path),
      builder: (_, over, _) => word(lit: over.isNotEmpty),
    );
  }
}

/// The room of the picture of an entry: as wide as a still where the folder
/// has any, so that the names stand under each other.
class EntryPicture extends StatelessWidget {
  const EntryPicture({
    super.key,
    required this.icon,
    this.url,
    this.seed = '',
    this.wide = false,
    this.folder = false,
  });

  final IconData icon;

  /// A still or a backdrop.
  final String? url;
  final String seed;
  final bool wide;
  final bool folder;

  @override
  Widget build(BuildContext context) {
    final h = ThingPicture.heightOf(context);
    final picture = ThingPicture(
      icon: icon,
      url: url,
      seed: seed,
      aspect: 16 / 9,
    );
    if (!wide) return SizedBox(width: h, height: h, child: picture);
    return SizedBox(
      width: h * 16 / 9,
      height: h,
      child: Center(child: picture),
    );
  }
}

/// Films by their ending, as the uploads and the lists show them.
IconData fileIcon(String name) {
  final ext = name.contains('.')
      ? name.substring(name.lastIndexOf('.') + 1).toLowerCase()
      : '';
  return switch (ext) {
    'mp4' ||
    'mkv' ||
    'mov' ||
    'avi' ||
    'webm' ||
    'm4v' ||
    'ts' ||
    'm2ts' ||
    '3gp' => Icons.movie_outlined,
    'jpg' ||
    'jpeg' ||
    'png' ||
    'heic' ||
    'webp' ||
    'gif' => Icons.image_outlined,
    'mp3' ||
    'flac' ||
    'm4a' ||
    'ogg' ||
    'opus' ||
    'wav' ||
    'm4b' => Icons.audiotrack_outlined,
    'iso' => Icons.album_outlined,
    _ => Icons.insert_drive_file_outlined,
  };
}

/// The global box of the widget of [context]: where a menu grows from.
Rect? boxOf(BuildContext context) {
  final box = context.findRenderObject();
  return box is RenderBox && box.hasSize
      ? box.localToGlobal(Offset.zero) & box.size
      : null;
}
