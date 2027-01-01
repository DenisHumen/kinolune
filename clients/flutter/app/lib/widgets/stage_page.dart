// SPDX-License-Identifier: MPL-2.0
//
// A page that does one important thing step by step (DSN-054): the first
// setup of a server, the settings going over to a new TV. A thing stands on
// the stage (a device, two of them and the way between), under it the
// question of this step, and one white action. In a narrow window all of it
// is one column, the action of a phone stays in sight over the keyboard; a wide one and a TV have the stage and the words on one
// side and the answers on the other, in the middle of the height.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAnimatedSize, PaMotion;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'back_icon.dart';
import 'form_window.dart' show FormFrame, FormOutset;
import 'soft_end.dart';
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
    // Read over the Scaffold, which keeps it from its body.
    final typing = MediaQuery.viewInsetsOf(context).bottom > 80;
    return Scaffold(
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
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
                      : _narrow(context, d, box, large, typing),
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
    // The same words stand large below: once is enough.
    final n = name == title ? null : name;
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          if (!d.isTv)
            Transform.translate(
              offset: const Offset(-10, 0),
              child: RowButton(
                key: backKey,
                icon: paBackIcon,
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

  Widget _words(
    BuildContext context, {
    required bool centred,
    bool small = false,
    bool brief = false,
  }) {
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
        if (lead case final words? when words.isNotEmpty && !brief) ...[
          const SizedBox(height: 8),
          Text(
            words,
            textAlign: align,
            style: (small ? theme.bodyMedium : theme.bodyLarge)?.copyWith(
              color: KColors.textSecondary,
            ),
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

  Widget _narrow(
    BuildContext context,
    KDensity d,
    BoxConstraints box,
    double large,
    bool typing,
  ) {
    final side = math.max(d.pageInsets.left, (box.maxWidth - 480) / 2);
    final foot = d.bottomOf(context);
    final asks = children.isNotEmpty;
    // Answers on a phone: the action stays in sight under them, also over
    // the keyboard, as long as a field and its name have room above it.
    final fixed =
        asks &&
        _acts &&
        d.isCompact(context) &&
        box.maxHeight - 56 - foot - (other == null ? 84 : 150) * large > 130;
    final motion = PaMotion.of(context);
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: side),
          child: _back(context),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, room) => SoftEnd(
              on: fixed,
              height: 24,
              child: MediaQuery.removePadding(
                context: context,
                // The action under it stands clear of the mini player.
                removeBottom: fixed,
                child: SingleChildScrollView(
                  key: scrollKey,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: room.maxHeight),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        side,
                        // Room for the light of the devices.
                        typing || (fixed && !d.isTv) ? 12 : 28,
                        side,
                        fixed ? 28 : foot + 20,
                      ),
                      child: Column(
                        // Little to say: it stands in the middle of the height.
                        mainAxisAlignment: asks
                            ? MainAxisAlignment.start
                            : MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // While something is typed the page is the question.
                          PaAnimatedSize(
                            duration: motion.normal,
                            curve: motion.emphasized,
                            alignment: Alignment.topCenter,
                            child: typing && asks
                                ? const SizedBox(width: double.infinity)
                                : Padding(
                                    padding: EdgeInsets.only(
                                      bottom: fixed ? 14 : 22,
                                    ),
                                    child: Center(child: art),
                                  ),
                          ),
                          _words(
                            context,
                            centred: true,
                            small: fixed,
                            // What is typed needs the height.
                            brief: typing && asks,
                          ),
                          if (asks) ...[
                            SizedBox(height: fixed ? 16 : 24),
                            ...children,
                          ],
                          if (_acts && !fixed) ...[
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
          ),
        ),
        if (fixed)
          Padding(
            padding: EdgeInsets.fromLTRB(
              side,
              4,
              side,
              math.max(16, MediaQuery.paddingOf(context).bottom + 8),
            ),
            child: _actions(context, sheet: true),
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
                  child: Padding(
                    padding: EdgeInsets.only(
                      // The name of the page is on the other side.
                      top: d.isTv ? top + 8 : top + 56,
                      bottom: foot,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Many answers scroll, the action stays in sight.
                        Flexible(
                          // The rows reach past their words.
                          child: FormOutset(
                            child: SoftEnd(
                              on: _acts,
                              height: 20,
                              child: SingleChildScrollView(
                                key: scrollKey,
                                padding: EdgeInsets.fromLTRB(
                                  d.isTv ? 14 : 12,
                                  6,
                                  d.isTv ? 14 : 12,
                                  _acts ? 22 : 0,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: children,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (_acts) _actions(context, sheet: false),
                      ],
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
