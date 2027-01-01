// SPDX-License-Identifier: MPL-2.0
//
// The page of a working list (DSN-054): sources, files, downloads, the list
// to check. One way back beside a large name, the actions of the page at
// its end, and under them one column of rows in the middle of a wide
// window. Its waiting, its failure and its emptiness look the same
// everywhere: [WorkWaiting], [WorkFailed], [WorkEmpty].

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'back_icon.dart';
import 'focusable.dart';
import 'thing_row.dart';
import 'waiting.dart';
import 'whole_words.dart';

/// How wide the column of a working page grows.
const kWorkMeasure = 1040.0;

class WorkPage extends StatelessWidget {
  const WorkPage({
    super.key,
    required this.title,
    required this.slivers,
    this.under,
    this.actions = const [],
    this.onBack,
    this.backKey,
    this.backLabel,
    this.measure = kWorkMeasure,
    this.scrollKey,
    this.floating,
    this.room = 0,
    this.root = false,
  });

  /// The first page of a section: there is nowhere to go back to.
  final bool root;

  final String title;

  /// Under the title: a path, a sentence.
  final Widget? under;

  /// At the end of the title; on a phone, round ones beside «Back» and wide
  /// ones under the title find their place by themselves.
  final List<Widget> actions;

  /// By default the page closes.
  final VoidCallback? onBack;
  final Key? backKey;
  final String? backLabel;
  final double measure;
  final Key? scrollKey;

  /// Their rows bring a margin of 12 of their own.
  final List<Widget> slivers;

  /// Over the end of the page (uploads on their way).
  final Widget? floating;

  /// Kept free over the bottom, under [floating] too: the notice card
  /// ([NoticeRoomPage]).
  final double room;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Scaffold(
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, box) {
            final middle = (box.maxWidth - measure) / 2;
            final left = math.max(d.pageInsets.left, middle);
            final right = math.max(d.pageInsets.right, middle);
            return Stack(
              children: [
                CustomScrollView(
                  key: scrollKey,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.only(left: left, right: right),
                      sliver: SliverToBoxAdapter(child: _head(context)),
                    ),
                    for (final s in slivers)
                      SliverPadding(
                        padding: EdgeInsets.only(
                          left: left - 12,
                          right: right - 12,
                        ),
                        sliver: s,
                      ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height:
                            d.bottomOf(context) +
                            room +
                            (floating == null ? 40 : 110),
                      ),
                    ),
                  ],
                ),
                if (floating case final f?)
                  Positioned(
                    left: left,
                    right: right,
                    bottom: d.bottomOf(context) + room,
                    child: Align(alignment: Alignment.bottomCenter, child: f),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _head(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final back = d.isTv || root
        ? null
        : RowButton(
            key: backKey,
            icon: paBackIcon,
            label: backLabel ?? context.l10n.commonBack,
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
          );
    final name = Semantics(
      header: true,
      child: WholeWords(title, heading: true, style: theme.headlineLarge),
    );
    final below = under == null
        ? null
        : Padding(padding: const EdgeInsets.only(top: 6), child: under);
    final Widget head;
    // A narrow window or large text: the name keeps its size on a line of
    // its own, the actions stand over it.
    final tight =
        actions.isNotEmpty &&
        !(root && d.isCompact(context)) &&
        MediaQuery.sizeOf(context).width /
                (MediaQuery.textScalerOf(context).scale(10) / 10) <
            640;
    if (root && !tight) {
      // Nothing to go back to: the actions stand beside the name.
      head = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [name, ?below],
            ),
          ),
          for (final a in actions) ...[const SizedBox(width: 10), a],
        ],
      );
    } else if (d.isCompact(context) || tight) {
      head = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (back != null)
                Transform.translate(offset: const Offset(-10, 0), child: back),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    for (final (i, a) in actions.indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      // Round ones keep their size, words may wrap.
                      if (i < actions.length - 1) a else Flexible(child: a),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          name,
          ?below,
        ],
      );
    } else {
      head = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (back != null) ...[
            Transform.translate(offset: const Offset(-10, 1), child: back),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [name, ?below],
            ),
          ),
          if (actions.isNotEmpty) ...[
            SizedBox(width: d.gap),
            FocusTraversalGroup(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (i, a) in actions.indexed) ...[
                    if (i > 0) SizedBox(width: d.isTv ? 16 : 10),
                    a,
                  ],
                ],
              ),
            ),
          ],
        ],
      );
    }
    return Padding(
      padding: EdgeInsets.only(
        top: d.isTv ? d.safeTop(context) : d.pageInsets.top,
        bottom: d.isTv ? 14 : 20,
      ),
      child: head,
    );
  }
}

/// The shapes of [ThingRow]s that are being read.
class WorkWaiting extends StatelessWidget {
  const WorkWaiting({super.key, this.rows = 6, this.label, this.picture});

  final int rows;

  /// What screen readers hear; by default «Loading».
  final String? label;

  /// The size of the picture of a row; by default a round sign.
  final Size? picture;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final side = ThingPicture.heightOf(context);
    return PaWaiting(
      label: label ?? context.l10n.commonLoading,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows; i++)
            Opacity(
              opacity: 1 - i / rows,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: d.isTv ? 14 : 12,
                  vertical: d.isTv ? 7 : 9,
                ),
                child: Row(
                  children: [
                    WaitingShape(
                      width: picture?.width ?? side,
                      height: picture?.height ?? side,
                      radius: picture == null ? side : d.cardRadius * .5,
                    ),
                    SizedBox(width: d.isTv ? 16 : 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          WaitingLine(
                            width: 120.0 + 34 * ((i * 5) % 4),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          WaitingLine(
                            width: 80.0 + 22 * ((i * 3) % 4),
                            style: rowDetailStyle(context),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// What went wrong, why, and one way on.
class WorkFailed extends StatelessWidget {
  const WorkFailed({
    super.key,
    required this.text,
    this.detail,
    this.action,
    this.icon = Icons.cloud_off_outlined,
  });

  final String text;
  final String? detail;
  final Widget? action;
  final IconData icon;

  @override
  Widget build(BuildContext context) =>
      WorkEmpty(icon: icon, title: text, message: detail, action: action);
}

/// Nothing here yet: a quiet sign, one sentence, one action that works.
class WorkEmpty extends StatelessWidget {
  const WorkEmpty({
    super.key,
    required this.title,
    this.message,
    this.messageKey,
    this.icon,
    this.picture,
    this.action,
  });

  final String title;
  final String? message;
  final Key? messageKey;
  final IconData? icon;

  /// Instead of [icon]: the crescent, on a page that waits for the user.
  final Widget? picture;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final low = MediaQuery.sizeOf(context).height < 480;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, low || d.isTv ? 12 : 56, 12, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!low)
                picture ?? ThingPicture(icon: icon, size: d.isTv ? 72 : 80),
              const SizedBox(height: 18),
              Text(title, textAlign: TextAlign.center, style: theme.titleLarge),
              if (message case final m? when m.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  m,
                  key: messageKey,
                  textAlign: TextAlign.center,
                  style: theme.bodyMedium?.copyWith(
                    color: KColors.textSecondary,
                  ),
                ),
              ],
              if (action case final a?) ...[const SizedBox(height: 22), a],
            ],
          ),
        ),
      ),
    );
  }
}

/// The way out of a page that holds nothing to press: on a TV something is
/// always lit. Null elsewhere, the arrow stands at the title there.
Widget? workWayOut(BuildContext context) => KDensity.of(context).isTv
    ? KButton(
        key: const ValueKey('work-way-out'),
        autofocus: true,
        icon: paBackIcon,
        label: context.l10n.commonBack,
        onPressed: () => Navigator.of(context).maybePop(),
      )
    : null;

/// A quiet notice inside a working page: a sign, words, an action.
class WorkNotice extends StatelessWidget {
  const WorkNotice({
    super.key,
    required this.icon,
    this.text,
    this.textKey,
    this.detail,
    this.tone,
    this.child,
    this.trailing,
    this.lit = false,
    this.margin = const EdgeInsets.fromLTRB(12, 0, 12, 14),
  });

  final IconData icon;
  final String? text;
  final Key? textKey;
  final String? detail;

  /// At its end: the chevron of a notice that opens something.
  final Widget? trailing;

  /// Under the pointer or the remote.
  final bool lit;
  final EdgeInsets margin;

  /// Colour of the sign.
  final Color? tone;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return Container(
      margin: margin,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: KColors.overlay(lit ? .11 : .06),
        borderRadius: BorderRadius.circular(d.controlRadius),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: tone ?? KColors.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (text case final t?)
                  Text(t, key: textKey, style: theme.bodyMedium),
                if (detail case final x? when x.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(x, style: rowDetailStyle(context)),
                ],
                ?child,
              ],
            ),
          ),
          if (trailing case final t?) ...[const SizedBox(width: 12), t],
        ],
      ),
    );
  }
}
