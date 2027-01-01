// SPDX-License-Identifier: MPL-2.0
//
// BUG-336: a page with its own «Save» asks before it is left with changes
// nobody saved, instead of dropping them.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'focusable.dart';
import 'k_overlays.dart';
import 'k_window.dart';

enum _Leave { save, discard }

/// Keeps the page of [child] open while [isDirty], and asks first.
class UnsavedChangesScope extends StatefulWidget {
  const UnsavedChangesScope({
    super.key,
    required this.changes,
    required this.isDirty,
    required this.onSave,
    required this.child,
  });

  /// Tells about edits that do not rebuild the page (a text field).
  final Listenable changes;
  final bool Function() isDirty;

  /// Saves and closes the page; stays on it when that fails.
  final Future<void> Function() onSave;
  final Widget child;

  static final _dirty = <Route<Object?>>{};

  /// Whether the top page of [nav] has changes nobody saved: leave it with
  /// [NavigatorState.maybePop], which asks, and not with a plain pop.
  static bool holds(NavigatorState nav) {
    Route<Object?>? top;
    nav.popUntil((r) {
      top = r;
      return true;
    });
    return _dirty.contains(top);
  }

  /// For [NavigatorState.popUntil] to the first page: stops at a page with
  /// changes nobody saved, since popUntil does not ask (BUG-733).
  static bool stopsAt(Route<dynamic> route) =>
      route.isFirst || _dirty.contains(route);

  @override
  State<UnsavedChangesScope> createState() => _UnsavedChangesScopeState();
}

class _UnsavedChangesScopeState extends State<UnsavedChangesScope> {
  Route<Object?>? _route;
  bool _asking = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    UnsavedChangesScope._dirty.remove(_route);
    super.dispose();
  }

  Future<void> _ask() async {
    if (_asking) return;
    _asking = true;
    final l = context.l10n;
    final answer = await showKDialog<_Leave>(
      context: context,
      builder: (c) => KWindow(
        key: const ValueKey('unsaved-dialog'),
        title: l.commonUnsavedTitle,
        message: l.commonUnsavedBody,
        actions: [
          KButton(
            key: const ValueKey('unsaved-discard'),
            label: l.commonUnsavedDiscard,
            onPressed: () => Navigator.pop(c, _Leave.discard),
          ),
          KButton(
            key: const ValueKey('unsaved-save'),
            primary: true,
            autofocus: KDensity.of(c).isTv,
            label: l.commonSave,
            onPressed: () => Navigator.pop(c, _Leave.save),
          ),
        ],
      ),
    );
    _asking = false;
    if (!mounted) return;
    switch (answer) {
      case _Leave.save:
        await widget.onSave();
      case _Leave.discard:
        Navigator.of(context).pop();
      case null:
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.changes,
    builder: (context, child) {
      final dirty = widget.isDirty();
      final route = _route;
      if (route != null) {
        dirty
            ? UnsavedChangesScope._dirty.add(route)
            : UnsavedChangesScope._dirty.remove(route);
      }
      return PopScope(
        canPop: !dirty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _ask();
        },
        child: child!,
      );
    },
    child: widget.child,
  );
}
