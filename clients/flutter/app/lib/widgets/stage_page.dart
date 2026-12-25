// SPDX-License-Identifier: MPL-2.0
//
// A page that does one important thing step by step (DSN-054): the first
// setup of a server, the settings going over to a new TV. A thing stands on
// the stage (a device, two of them and the way between), under it the
// question of this step, and one white action. In a narrow window all of it
// is one column; a wide one and a TV have the stage and the words on one
// side and the answers on the other, in the middle of the height.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'form_window.dart' show FormFrame;
import 'thing_row.dart';
import 'tv_form_focus.dart';
import 'whole_words.dart';

class StagePage extends StatelessWidget {
  const StagePage({
    super.key,
    this.name,
    required this.art,
    this.step,
    this.stepKey,
    required this.title,
    this.lead,
    this.children = const [],
    this.main,
    this.other,
    this.onBack,
    this.backKey,
    required this.place,
    this.scrollKey,
  });

  /// The page itself, small, beside «Back».
  final String? name;
  final Widget art;

  /// «Step 1 of 3».
  final String? step;
  final Key? stepKey;
  final String title;

  /// One quiet sentence.
  final String? lead;

  /// The answers.
  final List<Widget> children;

  /// A FormAction.
  final Widget? main;

  /// Quieter, under or beside it.
  final Widget? other;
  final VoidCallback? onBack;
  final Key? backKey;

  /// Another value is another step: it comes in and starts at its top.
  final Object place;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: TvFormFocus(
          child: LayoutBuilder(
            builder: (context, box) {
              final large = MediaQuery.textScalerOf(context).scale(10) / 10;
              final wide =
                  box.maxWidth / large >= 860 && box.maxWidth > box.maxHeight;
              return AnimatedSwitcher(
                duration: PaMotion.of(context).normal,
                child: KeyedSubtree(
                  key: ValueKey(place),
                  child: wide
                      ? _wide(context, d, box)
                      : _narrow(context, d, box),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _back(BuildContext context) {
    final d = KDensity.of(context);
    final n = name;
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          if (!d.isTv)
            Transform.translate(
              offset: const Offset(-10, 0),
              child: RowButton(
                key: backKey,
                icon: Icons.arrow_back_rounded,
                label: context.l10n.commonBack,
                onPressed: onBack ?? () => Navigator.of(context).maybePop(),
              ),
            ),
          if (n != null)
            Expanded(
              child: Text(
                n,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(color: KColors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _words(BuildContext context, {required bool centred}) {
    final theme = Theme.of(context).textTheme;
    final align = centred ? TextAlign.center : TextAlign.start;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        if (step case final s?)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              s,
              key: stepKey,
              textAlign: align,
              style: rowDetailStyle(context),
            ),
          ),
        Semantics(
          header: true,
          child: WholeWords(
            title,
            textAlign: align,
            style: theme.headlineMedium,
          ),
        ),
        if (lead case final words? when words.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            words,
            textAlign: align,
            style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
          ),
        ],
      ],
    );
  }

  Widget _actions(BuildContext context, {required bool sheet}) => FormFrame(
    sheet: sheet,
    child: FocusTraversalGroup(
      child: sheet
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (main case final m?)
                  TvFocusPlace(TvFocusRank.action, child: m),
                if (other case final o?) ...[
                  if (main != null) const SizedBox(height: 10),
                  TvFocusPlace(TvFocusRank.other, child: o),
                ],
              ],
            )
          : Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (main case final m?)
                  TvFocusPlace(TvFocusRank.action, child: m),
                if (other case final o?)
                  TvFocusPlace(TvFocusRank.other, child: o),
              ],
            ),
    ),
  );

  bool get _acts => main != null || other != null;

  Widget _narrow(BuildContext context, KDensity d, BoxConstraints box) {
    final side = math.max(d.pageInsets.left, (box.maxWidth - 480) / 2);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: side),
          child: _back(context),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, room) => SingleChildScrollView(
              key: scrollKey,
              // The light of the devices goes on under the header.
              clipBehavior: Clip.none,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: room.maxHeight),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    side,
                    16,
                    side,
                    d.bottomOf(context) + 20,
                  ),
                  child: Column(
                    // Little to say: it stands in the middle of the height.
                    mainAxisAlignment: children.isEmpty
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(child: art),
                      const SizedBox(height: 22),
                      _words(context, centred: true),
                      if (children.isNotEmpty) ...[
                        const SizedBox(height: 24),
                        ...children,
                      ],
                      if (_acts) ...[
                        const SizedBox(height: 26),
                        _actions(context, sheet: true),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _wide(BuildContext context, KDensity d, BoxConstraints box) {
    final measure = d.isTv ? 860.0 : 980.0;
    final side = math.max(d.pageInsets.left, (box.maxWidth - measure) / 2);
    final top = d.isTv ? d.safeTop(context) : 0.0;
    final foot = d.bottomOf(context) + 24;
    // Without answers everything stands in the middle.
    if (children.isEmpty) {
      return Stack(
        children: [
          Positioned.fill(
            child: Center(
              child: SingleChildScrollView(
                key: scrollKey,
                padding: EdgeInsets.fromLTRB(side, top + 56, side, foot),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      art,
                      const SizedBox(height: 28),
                      _words(context, centred: true),
                      if (_acts) ...[
                        const SizedBox(height: 26),
                        _actions(context, sheet: false),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(left: side, right: side, top: top, child: _back(context)),
        ],
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: side),
            child: Row(
              children: [
                Expanded(
                  flex: 9,
                  child: SingleChildScrollView(
                    padding: EdgeInsets.only(top: top + 56, bottom: foot),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        art,
                        const SizedBox(height: 24),
                        _words(context, centred: false),
                      ],
                    ),
                  ),
                ),
                SizedBox(width: d.isTv ? 48 : 64),
                Expanded(
                  flex: 10,
                  child: Center(
                    child: SingleChildScrollView(
                      key: scrollKey,
                      // The rows of the answers reach past their words.
                      clipBehavior: Clip.none,
                      padding: EdgeInsets.only(top: top + 56, bottom: foot),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ...children,
                          if (_acts) ...[
                            const SizedBox(height: 22),
                            _actions(context, sheet: false),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Positioned(left: side, right: side, top: top, child: _back(context)),
      ],
    );
  }
}
