// SPDX-License-Identifier: MPL-2.0
//
// A key, a login or an address in Settings (DSN-054): the name over a matte
// field, a word of help under it. There is no «Save»: what was typed is kept
// when the field is left (Enter, Tab, a tap elsewhere, the page closed), and
// a quiet tick says so. On a TV the remote stands on the field as on a row,
// and OK opens it: the keyboard does not come up by itself on the way past.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../l10n/l10n.dart';
import '../services/secure_store.dart';
import '../theme/kinolune_theme.dart';
import 'named_field.dart';
import 'settings_tiles.dart';

class SettingsField extends StatefulWidget {
  const SettingsField({
    super.key,
    required this.label,
    required this.controller,
    required this.onSave,
    this.fieldKey,
    this.hint,
    this.secret = false,
    this.keyboardType,
  });

  final String label;
  final TextEditingController controller;

  /// Keeps what is in the field; called only when it was changed. The page
  /// may be on its way out, so it must not use a [BuildContext]. False: not
  /// complete yet (a login without its password), nothing was kept. A
  /// [SecureStoreException] is said to the user (BUG-259).
  final Future<bool?> Function() onSave;
  final Key? fieldKey;

  /// What the value is for or where to get it, under the field.
  final String? hint;

  /// Hidden behind dots until the eye is pressed.
  final bool secret;
  final TextInputType? keyboardType;

  @override
  State<SettingsField> createState() => _SettingsFieldState();
}

class _SettingsFieldState extends State<SettingsField>
    with WidgetsBindingObserver {
  final _focus = FocusNode(debugLabel: 'settings-field');

  /// A TV: the field as a row of the page, and the eye beside it.
  final _row = FocusNode(debugLabel: 'settings-field-row');
  final _eye = FocusNode(debugLabel: 'settings-field-eye');
  bool _onRow = false;
  late bool _hidden = widget.secret;

  /// What the field held when it was entered; null: it is not being typed in.
  String? _before;
  bool _kept = false;

  /// The last save was refused: the next one is not left out.
  bool _again = false;
  ScaffoldMessengerState? _messenger;
  String _notSaved = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
    _notSaved = context.l10n.secretsNotSaved;
  }

  Timer? _tick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_focused);
  }

  /// The keys of a remote: OK opens the field, Right goes to the eye; from
  /// the open field Up and Down go on, Back closes it.
  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final ok =
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA;
    if (_row.hasPrimaryFocus) {
      if (ok) {
        if (e is KeyDownEvent) _focus.requestFocus();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowRight && widget.secret) {
        _eye.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_eye.hasPrimaryFocus) {
      if (k != LogicalKeyboardKey.arrowLeft) return KeyEventResult.ignored;
      _row.requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      final to = k == LogicalKeyboardKey.arrowUp
          ? TraversalDirection.up
          : TraversalDirection.down;
      if (!_row.focusInDirection(to)) _row.requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.gameButtonB ||
        k == LogicalKeyboardKey.select) {
      _row.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _focused() {
    if (_focus.hasFocus) {
      _before ??= widget.controller.text;
    } else {
      unawaited(_keep());
      _before = null;
    }
  }

  /// A phone may never come back to the app: kept before it goes.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_keep());
  }

  Future<void> _keep() async {
    final before = _before;
    if (before == null || (before == widget.controller.text && !_again)) {
      return;
    }
    _again = false;
    _before = widget.controller.text;
    final messenger = _messenger;
    final failed = _notSaved;
    try {
      if (await widget.onSave() == false || !mounted) return;
    } on SecureStoreException {
      // BUG-259: the keychain did not take it. Said also when the page is
      // gone; leaving the field again tries once more.
      _before = before;
      if (!_focus.hasFocus) _before = null;
      _again = true;
      if (messenger?.mounted ?? false) {
        messenger!.showSnackBar(SnackBar(content: Text(failed)));
      }
      return;
    }
    _tick?.cancel();
    setState(() => _kept = true);
    _tick = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _kept = false);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus.removeListener(_focused);
    unawaited(_keep());
    _tick?.cancel();
    _focus.dispose();
    _row.dispose();
    _eye.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final d = KDensity.of(context);
    _focus.skipTraversal = d.isTv;
    _eye.skipTraversal = d.isTv;
    if (!SettingsFound.shows(context, [widget.label, widget.hint])) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ExcludeSemantics(
                  child: Text(widget.label, style: theme.titleMedium),
                ),
              ),
              AnimatedOpacity(
                opacity: _kept ? 1 : 0,
                duration: PaMotion.of(context).fast,
                child: _kept
                    ? Semantics(
                        liveRegion: true,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_rounded,
                              size: 16,
                              color: KColors.textSecondary,
                            ),
                            const SizedBox(width: 4),
                            Text(l.settingsFieldKept, style: theme.labelSmall),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _asRow(
            d,
            Semantics(
              label: widget.label,
              child: NamedField(
                name: widget.label,
                controller: widget.controller,
                child: TextField(
                  key: widget.fieldKey,
                  controller: widget.controller,
                  focusNode: _focus,
                  obscureText: _hidden,
                  autocorrect: false,
                  enableSuggestions: !widget.secret,
                  keyboardType: widget.keyboardType,
                  // BUG-613: Flutter leaves the field in focus here on a
                  // touch screen, and nothing was kept or said.
                  onTapOutside: (_) => _focus.unfocus(),
                  onSubmitted: (_) {
                    unawaited(_keep());
                    if (d.isTv) _row.requestFocus();
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 13,
                    ),
                    suffixIcon: widget.secret
                        ? IconButton(
                            focusNode: _eye,
                            tooltip: _hidden ? l.commonShow : l.commonHide,
                            onPressed: () => setState(() => _hidden = !_hidden),
                            icon: Icon(
                              _hidden
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 20,
                            ),
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ),
          if (widget.hint case final hint?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(hint, style: settingsHintStyle(context)),
            ),
        ],
      ),
    );
  }

  Widget _asRow(KDensity d, Widget field) => !d.isTv
      ? field
      : Focus(
          focusNode: _row,
          onKeyEvent: _key,
          onFocusChange: (_) => setState(() => _onRow = _row.hasPrimaryFocus),
          child: AnimatedContainer(
            duration: PaMotion.of(context).duration(KMotion.focus),
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(d.controlRadius + 2.5),
              border: Border.all(
                color: _onRow ? KColors.focusFill : KColors.overlay(0),
                width: 2,
              ),
            ),
            child: field,
          ),
        );
}
