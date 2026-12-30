// SPDX-License-Identifier: MPL-2.0
//
// «Who is watching?» again when a TV wakes up (DSN-073,
// docs/design/tv-mode.md 10.9). Nobody touched it for half an hour and nothing
// played: whoever takes the remote now may be somebody else. The first press
// after that asks, whether the computer slept, the idle screen stood there or
// the app was behind another one.

import 'package:flutter/widgets.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;

import '../services/app_services.dart';
import '../tv_mode/tv_input_signal.dart';

class AskOnWake extends StatefulWidget {
  const AskOnWake({
    super.key,
    required this.enabled,
    this.now,
    required this.child,
  });

  /// The clock of the app when null.
  final DateTime Function()? now;

  /// The app looks as on a TV.
  final bool enabled;
  final Widget child;

  static const after = Duration(minutes: 30);

  @override
  State<AskOnWake> createState() => _AskOnWakeState();
}

class _AskOnWakeState extends State<AskOnWake> {
  /// When something was pressed or played last.
  DateTime? _last;

  @override
  void initState() {
    super.initState();
    if (widget.enabled) _listen();
    PlayerScreen.anyOpen.addListener(_touch);
  }

  void _listen() => TvInputSignal.instance
    ..attach()
    ..addListener(_onInput);

  void _deafen() => TvInputSignal.instance
    ..removeListener(_onInput)
    ..detach();

  @override
  void didUpdateWidget(AskOnWake old) {
    super.didUpdateWidget(old);
    if (widget.enabled == old.enabled) return;
    _last = null;
    widget.enabled ? _listen() : _deafen();
  }

  DateTime _now(AppServices s) => (widget.now ?? s.clock)();

  void _touch() => _last = _now(Services.read(context));

  void _onInput() {
    final services = Services.read(context);
    final now = _now(services);
    final last = _last;
    _last = now;
    if (last == null || now.difference(last) < AskOnWake.after) return;
    // They were here all the time.
    if (PlayerScreen.anyOpen.value ||
        services.music.playing ||
        services.audiobooks.player.playing) {
      return;
    }
    services.profileControl.askOnWake();
  }

  @override
  void dispose() {
    PlayerScreen.anyOpen.removeListener(_touch);
    if (widget.enabled) _deafen();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
