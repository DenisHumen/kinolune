// SPDX-License-Identifier: MPL-2.0

import '../integration/player.dart' show PlayerScreen, SystemMediaSession;
import '../platform/app_menu.dart' show AppMenuModel;
import '../shell/app_shell.dart' show Section;
import 'gamepad_input.dart';
import 'tv_mode.dart';

/// The gamepad's buttons that act on the app itself (TV-005).
class ShellPadActions implements PadActions {
  ShellPadActions(this._tvMode);

  final TvMode Function() _tvMode;

  @override
  bool get playing => PlayerScreen.anyOpen.value;

  @override
  void section(int by) => AppMenuModel.instance.shell?.stepSection(by);

  @override
  void settings() => AppMenuModel.instance.shell?.select(Section.settings);

  @override
  void playPause() => SystemMediaSession.instance.togglePlay();

  @override
  void toggleTvMode() => _tvMode().toggle();
}
