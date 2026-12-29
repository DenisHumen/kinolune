// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../integration/player.dart' show PlayerScreen, SystemMediaSession;
import '../platform/app_menu.dart' show AppMenuModel;
import '../shell/app_shell.dart' show AppShellState, Section;
import '../widgets/tv_focus.dart' show closeFocusedMenu;
import 'gamepad_input.dart';
import 'quick_menu/quick_menu.dart';
import 'tv_input_signal.dart';
import 'tv_mode.dart';
import 'tv_root.dart';

/// The gamepad's buttons that act on the app itself (TV-005).
class ShellPadActions implements PadActions {
  ShellPadActions(this._tvMode, {this.navigator, this.locked, this.tv});

  final TvMode Function() _tvMode;

  /// The app's root navigator: pages over the shell.
  final GlobalKey<NavigatorState>? navigator;

  /// App Lock covers the app: what is under it stays as it is (BUG-257).
  final bool Function()? locked;

  /// The frame of the TV mode (DSN-064).
  final TvRootState? Function()? tv;

  bool get _locked => locked?.call() ?? false;

  /// These buttons press no key: the TV mode is told of them here.
  void _signal() => TvInputSignal.instance.report();

  /// The shell, unless a page or a dialog is over it: what changes there
  /// would not be seen.
  AppShellState? get _shell {
    if (_locked) return null;
    final shell = AppMenuModel.instance.shell;
    if (shell == null || !shell.mounted) return null;
    return ModalRoute.of(shell.context)?.isCurrent ?? true ? shell : null;
  }

  @override
  bool get playing => PlayerScreen.anyOpen.value;

  @override
  void section(int by) {
    _signal();
    _shell?.stepSection(by);
  }

  @override
  void settings() {
    _signal();
    // DSN-064: the menu button is the quick menu; Settings are in it.
    if (_tvMode().on && toggleTvQuickMenu(tv?.call())) return;
    _shell?.select(Section.settings);
  }

  @override
  void search() {
    _signal();
    _shell?.openSearch();
  }

  @override
  void playPause() => SystemMediaSession.instance.togglePlay();

  @override
  void toggleTvMode() => _tvMode().toggle();

  @override
  void back() {
    if (_locked || closeFocusedMenu()) return;
    unawaited(navigator?.currentState?.maybePop());
  }

  @override
  void scroll(double by) {
    _signal();
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted) return;
    for (
      var s = Scrollable.maybeOf(context);
      s != null;
      s = Scrollable.maybeOf(s.context)
    ) {
      final p = s.position;
      if (p.axis == Axis.vertical && p.hasContentDimensions) {
        p.pointerScroll(p.axisDirection == AxisDirection.up ? -by : by);
        return;
      }
    }
  }
}
