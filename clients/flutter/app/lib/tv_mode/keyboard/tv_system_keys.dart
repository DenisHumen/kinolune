// SPDX-License-Identifier: MPL-2.0
//
// BUG-699: the keyboard of the system on a TV box. «Done» on it lets the focus
// go, and the remote was nowhere: nothing lit, «Down» went to the arrow of the
// title. And it stands over the lower half of the screen without telling the
// app, so that the field under it was half hidden.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../sync/remote_input.dart' show FocusedTextField;
import '../../widgets/tv_focus.dart';

class TvSystemKeys {
  TvSystemKeys() {
    current = this;
    FocusManager.instance.addListener(_onFocus);
  }

  /// The one of a TV box that is on; null on a computer.
  static TvSystemKeys? current;

  FocusedTextField? _field;
  EditableTextState? _raised;
  bool _gone = false;

  void dispose() {
    _gone = true;
    if (identical(current, this)) current = null;
    FocusManager.instance.removeListener(_onFocus);
  }

  void _onFocus() {
    final before = _field;
    _raised = null;
    final now = _field = FocusedTextField.of(
      FocusManager.instance.primaryFocus,
    );
    if (now != null) {
      if (!identical(now.state, before?.state)) _after(2, () => _raise(now));
    } else if (before != null) {
      _after(1, () => _goOn(before));
    }
  }

  void _after(int frames, VoidCallback then) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (_gone) return;
        frames > 1 ? _after(frames - 1, then) : then();
      })
      ..scheduleFrame();
  }

  /// Whether [node] is the field this keeps in the upper half: nothing else
  /// scrolls the page for it.
  static bool holds(FocusNode node) {
    final raised = current?._raised;
    return raised != null &&
        identical(raised, FocusedTextField.of(node)?.state);
  }

  /// To the upper half, where the keys do not stand.
  void _raise(FocusedTextField f) {
    if (!identical(_field?.state, f.state) || !f.state.mounted) return;
    final context = f.state.context;
    final box = context.findRenderObject();
    final page = Scrollable.maybeOf(context, axis: Axis.vertical);
    if (box is! RenderBox || !box.hasSize || page == null) return;
    final height = MediaQuery.sizeOf(context).height;
    final foot = box.localToGlobal(Offset(0, box.size.height)).dy;
    final p = page.position;
    if (foot < height * .46 || !p.hasContentDimensions) return;
    final to = (p.pixels + foot - height * .36).clamp(
      p.minScrollExtent,
      p.maxScrollExtent,
    );
    if (to - p.pixels < .5) return;
    _raised = f.state;
    unawaited(
      p.animateTo(
        to,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  /// From a field that is done to what stands under it.
  void _goOn(FocusedTextField f) {
    // The answer may have closed the window: nothing of it takes the focus.
    if (!f.state.mounted ||
        !(ModalRoute.of(f.state.context)?.isCurrent ?? true)) {
      return;
    }
    final now = FocusManager.instance.primaryFocus;
    final node = f.state.widget.focusNode;
    if (now is! FocusScopeNode ||
        now.focusedChild != null ||
        !node.canRequestFocus ||
        !identical(node.nearestScope, now)) {
      return;
    }
    TvFocus.below(node)?.requestFocus();
  }
}
