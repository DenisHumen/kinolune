// SPDX-License-Identifier: MPL-2.0
//
// The keyboard on the screen of the TV mode of a computer (DSN-070,
// docs/design/tv-mode.md 10.6, 12.5); a TV box has the system's. No form
// knows of it: it follows the focus, as typing from the phone does
// (sync/remote_input.dart), and writes into the field that has it.
//
// The field keeps the focus all the time, the keys only light up: a field
// without the focus stops being edited. So the arrows are taken before any
// widget sees them while the keyboard is up.
//
// It comes up when a field gets the focus by itself (a window opened, the
// next field of a form) or on «OK»; an arrow that only goes through a field
// and a click of the mouse bring nothing. The first letter of a real keyboard
// puts it away until the remote is back.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../platform/key_press.dart';
import '../../sync/device_sync.dart' show RemoteInputField;
import '../../sync/remote_input.dart' show FocusedTextField;
import '../../theme/kinolune_theme.dart' show KColors, KDensity;
import '../parts/tv_parts.dart';
import '../tv_input_signal.dart';
import 'tv_keys.dart';

/// Buttons of a gamepad that press no key.
enum TvPadKey { shift, language, space, done }

/// A page whose field is in sight over the keyboard: nothing is written over
/// the keys a second time.
class TvKeyboardPlace extends InheritedWidget {
  const TvKeyboardPlace({super.key, this.onLeave, required super.child});

  /// «Up» from the upper keys: to what the page has found.
  final VoidCallback? onLeave;

  static TvKeyboardPlace? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TvKeyboardPlace>();

  @override
  bool updateShouldNotify(TvKeyboardPlace old) => onLeave != old.onLeave;
}

class TvKeyboard extends ChangeNotifier {
  TvKeyboard() {
    FocusManager.instance
      ..addListener(_onFocus)
      ..addEarlyKeyEventHandler(_onKey);
    keyPressFirst.add(_onMade);
    TvInputSignal.instance.addListener(_onInput);
  }

  /// The one of the TV mode that is on; null outside it.
  static final current = ValueNotifier<TvKeyboard?>(null);

  FocusedTextField? _field;
  FocusedTextField? get field => _open ? _field : null;

  /// The keys are on the screen.
  bool get open => _open;
  bool _open = false;

  TvKeysKind get kind => _kind;
  TvKeysKind _kind = TvKeysKind.text;
  TvAlphabet get alphabet => _alphabet;
  TvAlphabet _alphabet = TvAlphabet.en;

  /// The one words were written with last.
  TvAlphabet? _ofWords;
  TvShift get shift => _shift;
  TvShift _shift = TvShift.off;
  bool get symbols => _symbols;
  bool _symbols = false;

  /// What is hidden is shown.
  bool get shown => _shown;
  bool _shown = false;

  /// The last letter of what is hidden, for a moment.
  bool get lastSeen => _seen?.isActive ?? false;
  Timer? _seen;

  int row = 0, at = 0;

  /// Where along the rows the remote goes up and down.
  double _x = 0;

  /// As it was drawn last.
  TvKeysPlan? plan;

  /// The last input was an arrow or the mouse: the focus only passes by.
  bool _passing = false;

  /// Letters come from a real keyboard.
  bool _typed = false;
  bool _gone = false;

  /// Keys that went down here: their «up» is not for the page.
  final _down = <LogicalKeyboardKey>{};

  @override
  void dispose() {
    _gone = true;
    FocusManager.instance
      ..removeListener(_onFocus)
      ..removeEarlyKeyEventHandler(_onKey);
    keyPressFirst.remove(_onMade);
    TvInputSignal.instance.removeListener(_onInput);
    _seen?.cancel();
    super.dispose();
  }

  void _tell() {
    if (_gone) return;
    // The focus may move while the tree is built.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_gone) notifyListeners();
      });
    } else {
      notifyListeners();
    }
  }

  void _onInput() {
    if (TvInputSignal.instance.last != TvInputSource.pointer) return;
    _passing = true;
  }

  void _onFocus() {
    final now = FocusedTextField.of(FocusManager.instance.primaryFocus);
    if (now != null && identical(now.state, _field?.state)) return;
    _field = now;
    if (now == null) {
      close();
    } else if (_passing || _typed) {
      close();
    } else {
      show();
    }
  }

  void show() {
    final f = _field;
    if (f == null || !f.state.mounted) return;
    final w = f.state.widget;
    final number = w.keyboardType.index == TextInputType.number.index;
    _kind = switch (f.field) {
      _ when number || f.field == RemoteInputField.pin => TvKeysKind.digits,
      RemoteInputField.password => TvKeysKind.password,
      RemoteInputField.address => TvKeysKind.address,
      RemoteInputField.username => TvKeysKind.latin,
      _ => TvKeysKind.text,
    };
    _alphabet = _kind == TvKeysKind.text
        ? _ofWords ?? _own(f.state.context)
        : TvAlphabet.en;
    _shift = TvShift.off;
    _symbols = false;
    _shown = false;
    row = 0;
    at = 0;
    _x = 0;
    _open = true;
    _tell();
  }

  static TvAlphabet _own(BuildContext context) =>
      switch (Localizations.localeOf(context).languageCode) {
        'ru' => TvAlphabet.ru,
        'uk' => TvAlphabet.uk,
        _ => TvAlphabet.en,
      };

  void close() {
    if (!_open) return;
    _open = false;
    _seen?.cancel();
    _tell();
  }

  // ---- the keys

  KeyEventResult _onKey(KeyEvent e) =>
      _take(e, made: false) ? KeyEventResult.handled : KeyEventResult.ignored;

  bool _onMade(KeyEvent e) => _take(e, made: true);

  static final _ok = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
  };
  static final _back = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.gameButtonB,
  };
  static final _arrows = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  };

  bool _take(KeyEvent e, {required bool made}) {
    final key = e.logicalKey;
    if (e is KeyUpEvent) return _down.remove(key);
    if (e is KeyDownEvent) {
      _passing = _arrows.contains(key);
      if (!made && _isLetter(e)) {
        // It goes on to the field by the way of every keyboard.
        _typed = true;
        close();
        return false;
      }
      if (made || _arrows.contains(key) || key == LogicalKeyboardKey.select) {
        _typed = false;
      }
    }
    // A field that is gone from the tree with the focus still said to be on it.
    if (_field case final f? when !f.state.mounted) {
      _field = null;
      close();
    }
    if (_field == null) return false;
    if (!_open) {
      final asks =
          e is KeyDownEvent &&
          _ok.contains(key) &&
          // «Enter» of someone who types sends the form.
          !(_typed && key != LogicalKeyboardKey.select);
      if (!asks) return false;
      _down.add(key);
      show();
      return true;
    }
    final taken = _press(key, repeat: e is! KeyDownEvent);
    if (taken) _down.add(key);
    return taken;
  }

  static bool _isLetter(KeyDownEvent e) {
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) {
      return false;
    }
    final c = e.character;
    return e.logicalKey == LogicalKeyboardKey.backspace ||
        c != null && c.isNotEmpty && c.codeUnitAt(0) >= 0x20 && c != '\x7f';
  }

  bool _press(LogicalKeyboardKey key, {required bool repeat}) {
    if (_arrows.contains(key)) {
      _move(key, repeat: repeat);
      return true;
    }
    if (_ok.contains(key)) {
      final k = _keys?.rows[row][at];
      // Held, only what is erased goes on.
      if (k != null && (!repeat || k.does == TvKeyDoes.erase)) press(k);
      return true;
    }
    if (_back.contains(key)) {
      if (!repeat) close();
      return true;
    }
    if (key == LogicalKeyboardKey.gameButtonX) {
      _erase();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaRewind) {
      _caret(-1);
      return true;
    }
    if (key == LogicalKeyboardKey.mediaFastForward) {
      _caret(1);
      return true;
    }
    return false;
  }

  /// A button of a gamepad; false when the keyboard has no use for it.
  bool pad(TvPadKey button) {
    if (!_open) return false;
    final digits = _kind == TvKeysKind.digits;
    switch (button) {
      case TvPadKey.shift when !digits:
        press(const TvKey(TvKeyDoes.shift));
      case TvPadKey.language when !digits:
        press(const TvKey(TvKeyDoes.language));
      case TvPadKey.space when !digits:
        press(const TvKey(TvKeyDoes.space));
      case TvPadKey.done:
        press(const TvKey(TvKeyDoes.done));
      default:
    }
    // Not a section and not the menu while someone writes.
    return true;
  }

  TvKeysPlan? get _keys => plan;

  void _move(LogicalKeyboardKey key, {required bool repeat}) {
    final p = _keys;
    if (p == null) return;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      final n = p.rows[row].length;
      at = (at + (key == LogicalKeyboardKey.arrowRight ? 1 : n - 1)) % n;
      _x = p.centre(row, at);
    } else {
      final to = row + (key == LogicalKeyboardKey.arrowDown ? 1 : -1);
      if (to < 0) {
        final leave = TvKeyboardPlace.of(_field!.state.context)?.onLeave;
        if (leave == null || repeat) return;
        close();
        leave();
        return;
      }
      if (to >= p.rows.length) return;
      if (_x == 0) _x = p.centre(row, at);
      row = to;
      at = p.nearest(row, _x);
    }
    _tell();
  }

  void press(TvKey k) {
    switch (k.does) {
      case TvKeyDoes.type:
        _write(letter(k));
        if (_shift == TvShift.once) _shift = TvShift.off;
      case TvKeyDoes.space:
        _write(' ');
      case TvKeyDoes.erase:
        _erase();
      case TvKeyDoes.shift:
        _shift = TvShift.values[(_shift.index + 1) % TvShift.values.length];
      case TvKeyDoes.symbols:
        _symbols = !_symbols;
      case TvKeyDoes.language:
        // The person's own first, English last.
        final own = _own(_field!.state.context);
        final all = {own, TvAlphabet.ru, TvAlphabet.uk, TvAlphabet.en}.toList();
        _symbols = false;
        _alphabet = all[(all.indexOf(_alphabet) + 1) % all.length];
        if (_kind == TvKeysKind.text) _ofWords = _alphabet;
      case TvKeyDoes.show:
        _shown = !_shown;
      case TvKeyDoes.done:
        _done();
        return;
    }
    _tell();
  }

  /// What [k] writes now.
  String letter(TvKey k) =>
      _shift == TvShift.off || k.text.length > 1 || _symbols
      ? k.text
      : k.text.toUpperCase();

  void _set(String text, int caret) => _field!.state.userUpdateTextEditingValue(
    TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret),
    ),
    SelectionChangedCause.keyboard,
  );

  /// Where the next letter goes, what it takes the place of.
  (String, TextSelection) get _now {
    final v = _field!.state.textEditingValue;
    final s = v.selection;
    return (
      v.text,
      s.isValid ? s : TextSelection.collapsed(offset: v.text.length),
    );
  }

  void _write(String what) {
    final (text, s) = _now;
    _seen?.cancel();
    _seen = Timer(const Duration(milliseconds: 1500), _tell);
    _set(text.replaceRange(s.start, s.end, what), s.start + what.length);
  }

  void _erase() {
    final (text, s) = _now;
    _seen?.cancel();
    if (!s.isCollapsed) {
      _set(text.replaceRange(s.start, s.end, ''), s.start);
    } else if (s.start > 0) {
      final kept = text.substring(0, s.start).characters.skipLast(1).toString();
      _set(kept + text.substring(s.start), kept.length);
    }
    _tell();
  }

  void _caret(int by) {
    final (text, s) = _now;
    final to = by < 0
        ? text.substring(0, s.start).characters.skipLast(1).toString().length
        : s.end + (text.substring(s.end).characters.firstOrNull ?? '').length;
    _set(text, to);
    _tell();
  }

  void _done() {
    final state = _field!.state;
    final node = state.widget.focusNode;
    final action = state.widget.textInputAction ?? TextInputAction.done;
    close();
    // The next field is asked for, by a click on a key too.
    _passing = false;
    if (action != TextInputAction.newline) state.performAction(action);
    // A field that is done lets the focus go, and the remote would be
    // nowhere.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final now = FocusManager.instance.primaryFocus;
      if (now is FocusScopeNode && (node.context?.mounted ?? false)) {
        _passing = true;
        node.requestFocus();
      }
    });
  }
}

/// The keys, at the foot of the screen.
class TvKeyboardPanel extends StatelessWidget {
  const TvKeyboardPanel({super.key, required this.keyboard});

  final TvKeyboard keyboard;

  /// How much of the screen the keys take, over the foot of it.
  static double heightOn(Size screen) {
    final low = screen.height < tvPx(1000);
    return 5 * ((low ? 30 : 36) + TvKeysPlan.gap) + tvPx(60) + tvPx(28);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: keyboard,
    builder: (context, _) {
      final f = keyboard.field;
      if (f == null || !f.state.mounted) return const SizedBox.shrink();
      final size = MediaQuery.sizeOf(context);
      final margin = KDensity.of(context).pageInsets.left;
      final low = size.height < tvPx(1000);
      final plan = keyboard.plan = TvKeysPlan(
        tvKeyRows(keyboard.kind, keyboard.alphabet, symbols: keyboard.symbols),
        room: size.width - 2 * margin,
        low: low,
      );
      final own = TvKeyboardPlace.of(f.state.context) == null;
      final foot = tvPx(60);
      final block = SizedBox(
        width: plan.width,
        height: plan.tall,
        child: Stack(
          children: [
            for (final (r, row) in plan.rows.indexed)
              for (final (i, k) in row.indexed)
                Positioned(
                  left: plan.left(r, i),
                  top: r * (plan.height + TvKeysPlan.gap),
                  width: plan.widthOf(k),
                  height: plan.height,
                  child: _Key(
                    keyboard: keyboard,
                    k: k,
                    lit: keyboard.row == r && keyboard.at == i,
                  ),
                ),
          ],
        ),
      );
      // A tap here is not a tap outside the field.
      return TextFieldTapRegion(
        child: Stack(
          key: const ValueKey('tv-keyboard'),
          fit: StackFit.expand,
          children: [
            // The page goes back; in a search only where the keys stand.
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      KColors.bgBase.withValues(alpha: own ? .84 : 0),
                      KColors.bgBase.withValues(alpha: own ? .92 : .0),
                      KColors.bgBase.withValues(alpha: .96),
                      KColors.bgBase,
                    ],
                    stops: [
                      0,
                      math.max(
                        0,
                        1 - (heightOn(size) + tvPx(70)) / size.height,
                      ),
                      1 - heightOn(size) / size.height,
                      1,
                    ],
                  ),
                ),
              ),
            ),
            if (own)
              Positioned(
                left: margin,
                right: margin,
                bottom: foot + plan.tall + tvPx(36),
                child: Center(
                  child: _Echo(keyboard: keyboard, field: f),
                ),
              ),
            Positioned(
              left: margin,
              right: margin,
              bottom: foot,
              child: Center(child: block),
            ),
          ],
        ),
      );
    },
  );
}

class _Key extends StatelessWidget {
  const _Key({required this.keyboard, required this.k, required this.lit});

  final TvKeyboard keyboard;
  final TvKey k;
  final bool lit;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final ink = TvMatte.ink(focused: lit);
    final chosen = switch (k.does) {
      TvKeyDoes.shift => keyboard.shift != TvShift.off,
      TvKeyDoes.symbols => keyboard.symbols,
      TvKeyDoes.show => keyboard.shown,
      _ => false,
    };
    Widget icon(IconData i) => Icon(i, size: tvPx(34), color: ink);
    Widget words(String s, {double size = 31}) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        s,
        maxLines: 1,
        // The key does not grow with the text of the system.
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontSize: tvPx(size),
          height: 1.2,
          fontWeight: FontWeight.w500,
          color: ink,
        ),
      ),
    );
    final (String said, Widget face) = switch (k.does) {
      TvKeyDoes.type => (
        keyboard.letter(k),
        words(keyboard.letter(k), size: k.text.length > 1 ? 27 : 31),
      ),
      TvKeyDoes.space => (l.tvKeySpace, words(l.tvKeySpace, size: 27)),
      TvKeyDoes.done => (l.commonDone, words(l.commonDone, size: 27)),
      TvKeyDoes.erase => (l.tvKeyErase, icon(Icons.backspace_outlined)),
      TvKeyDoes.shift => (
        l.tvKeyShift,
        icon(
          keyboard.shift == TvShift.lock
              ? Icons.keyboard_capslock_rounded
              : Icons.arrow_upward_rounded,
        ),
      ),
      // l10n-ignore-start
      TvKeyDoes.symbols => (
        l.tvKeySymbols,
        words(
          keyboard.symbols
              ? (keyboard.alphabet == TvAlphabet.en ? 'abc' : 'абв')
              : '#+=',
          size: 25,
        ),
      ),
      // l10n-ignore-end
      TvKeyDoes.language => (
        l.tvKeyLanguage,
        words(keyboard.alphabet.sign, size: 27),
      ),
      TvKeyDoes.show => (
        keyboard.shown ? l.tvKeyHide : l.commonShow,
        words(keyboard.shown ? l.tvKeyHide : l.commonShow, size: 27),
      ),
    };
    return Semantics(
      button: true,
      label: said,
      selected: lit,
      excludeSemantics: true,
      onTap: () => keyboard.press(k),
      child: GestureDetector(
        key: ValueKey(
          'tv-key-${k.does == TvKeyDoes.type ? k.text : k.does.name}',
        ),
        behavior: HitTestBehavior.opaque,
        onTap: () => keyboard.press(k),
        child: TvMatte(
          focused: lit,
          chosen: chosen,
          radius: tvPx(16),
          padding: EdgeInsets.symmetric(horizontal: tvPx(8)),
          child: Center(child: face),
        ),
      ),
    );
  }
}

/// The question and what was written, over the keys: the field itself may lie
/// under them.
class _Echo extends StatelessWidget {
  const _Echo({required this.keyboard, required this.field});

  final TvKeyboard keyboard;
  final FocusedTextField field;

  @override
  Widget build(BuildContext context) {
    final state = field.state;
    final controller = state.widget.controller;
    final deco = state.context
        .findAncestorWidgetOfExactType<InputDecorator>()
        ?.decoration;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: tvPx(1040)),
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final v = controller.value;
          final caret = v.selection.isValid
              ? v.selection.extentOffset
              : v.text.length;
          final style = TextStyle(
            fontSize: tvPx(38),
            height: 1.25,
            color: TvColours.text,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (field.label ?? deco?.hintText case final asks?)
                Padding(
                  padding: EdgeInsets.only(bottom: tvPx(24)),
                  child: Text(
                    asks,
                    key: const ValueKey('tv-keyboard-asks'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style.copyWith(
                      fontSize: tvPx(48),
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.2,
                    ),
                  ),
                ),
              Container(
                height: tvPx(96),
                padding: EdgeInsets.symmetric(horizontal: tvPx(32)),
                alignment: AlignmentDirectional.centerStart,
                decoration: BoxDecoration(
                  color: TvColours.matte,
                  borderRadius: BorderRadius.circular(tvPx(24)),
                  border: Border.all(color: TvColours.focus, width: tvPx(3)),
                ),
                child: ClipRect(
                  // Its end is in sight, where the letters come.
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    reverse: true,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: _face(v.text, caret, before: true)),
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Container(
                              width: tvPx(3),
                              height: tvPx(48),
                              color: TvColours.focus,
                            ),
                          ),
                          TextSpan(text: _face(v.text, caret, before: false)),
                        ],
                      ),
                      key: const ValueKey('tv-keyboard-text'),
                      maxLines: 1,
                      style: style,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  String _face(String text, int caret, {required bool before}) {
    final part = before ? text.substring(0, caret) : text.substring(caret);
    if (!field.secret || keyboard.shown) return part;
    final last = before && keyboard.lastSeen && part.isNotEmpty;
    final n = part.characters.length;
    return last ? '•' * (n - 1) + part.characters.last : '•' * n;
  }
}
