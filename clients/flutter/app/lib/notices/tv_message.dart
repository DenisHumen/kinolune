// SPDX-License-Identifier: MPL-2.0
//
// A message on a TV (DSN-074, docs/design/tv-mode.md 10.12): at the right
// under the bar, read and gone. No buttons and no focus: from a sofa a card
// that takes the remote is in the way of the film. What it offers waits in
// «Уведомления» of the quick menu.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../tv_mode/parts/tv_parts.dart';
import '../tv_mode/tv_root.dart';
import 'in_app_notices.dart';

/// Says [words] over whatever is open, a film too, for the time of a message:
/// only what is in the way of watching is said so.
void showTvWords(TvRootState root, String id, NoticeText words) {
  final said = InAppNotice(
    id: id,
    kind: InAppNoticeKind.availability,
    title: words,
  );
  root.show(
    TvSlot.notice,
    (_) => Align(
      alignment: Alignment.topRight,
      child: Padding(
        padding: EdgeInsets.only(top: tvPx(156), right: tvPx(80)),
        child: _Passing(
          root: root,
          child: TvMessage(notice: said),
        ),
      ),
    ),
  );
}

/// Goes after the time of a message.
class _Passing extends StatefulWidget {
  const _Passing({required this.root, required this.child});

  final TvRootState root;
  final Widget child;

  @override
  State<_Passing> createState() => _PassingState();
}

class _PassingState extends State<_Passing> {
  late final Timer _gone;

  @override
  void initState() {
    super.initState();
    _gone = Timer(InAppNotice.defaultDuration, () {
      if (widget.root.mounted) widget.root.hide(TvSlot.notice);
    });
  }

  @override
  void dispose() {
    _gone.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class TvMessage extends StatelessWidget {
  const TvMessage({super.key, required this.notice});

  final InAppNotice notice;

  /// x 1320–1840 of 1920.
  static final width = tvPx(520);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final body = notice.body?.call(l);
    return IgnorePointer(
      child: SizedBox(
        width: width,
        child: TvGlass(
          key: const ValueKey('tv-message'),
          place: TvGlassPlace.panel,
          padding: EdgeInsets.all(tvPx(24)),
          child: Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  notice.title(l),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge?.copyWith(
                    fontSize: tvPx(29),
                    height: 38 / 29,
                    color: TvColours.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (body != null && body.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: tvPx(6)),
                    child: Text(
                      body,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium?.copyWith(
                        fontSize: tvPx(25),
                        height: 34 / 25,
                        color: TvColours.textSecond,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
