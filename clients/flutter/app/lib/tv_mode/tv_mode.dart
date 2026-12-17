// SPDX-License-Identifier: MPL-2.0
//
// TV-005: «Режим ТВ» on a computer (what Steam calls Big Picture): the whole
// app as on a TV box — the top menu, large cards, focus moved with a gamepad
// or the arrows — over the full screen. Turned on and off while the app
// runs; nothing that plays stops.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../platform/form_factor.dart';
import '../services/preferences.dart';

/// `kinolune --tv` starts in the TV mode.
const kTvModeArgument = '--tv'; // l10n-ignore

class TvMode extends ChangeNotifier {
  TvMode({required this.preferences, bool? supported, this._fullscreen})
    : supported = supported ?? _desktop;

  static bool get _desktop =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  final Preferences preferences;

  /// Only a computer: a TV box is always like this, a phone never.
  final bool supported;

  /// Makes the window fill the screen or not.
  final Future<void> Function(bool on)? _fullscreen;

  /// «Открывать при запуске».
  final ValueNotifier<bool> onStart = ValueNotifier(false);

  bool _on = false;
  bool get on => _on;

  /// Reads the setting; [arguments] are those of the process.
  Future<void> load({List<String> arguments = const []}) async {
    if (!supported) return;
    onStart.value = await preferences.read(Preferences.tvModeOnStart) == 'true';
    if (onStart.value || arguments.contains(kTvModeArgument)) set(true);
  }

  void set(bool on) {
    if (!supported || on == _on) return;
    _on = on;
    // The focus is always seen, as on a TV; here, before anything builds.
    FocusManager.instance.highlightStrategy = on
        ? FocusHighlightStrategy.alwaysTraditional
        : FocusHighlightStrategy.automatic;
    notifyListeners();
    final change = _fullscreen?.call(on);
    if (change != null) {
      unawaited(
        change.catchError((Object e) => debugPrint('TV mode: window: $e')),
      );
    }
  }

  void toggle() => set(!_on);

  Future<void> setOnStart(bool value) {
    onStart.value = value;
    return preferences.write(Preferences.tvModeOnStart, value ? 'true' : null);
  }

  /// How the app looks now on a device that is [own] by itself.
  FormFactor formFactor(FormFactor own) => _on ? FormFactor.tv : own;

  @override
  void dispose() {
    onStart.dispose();
    super.dispose();
  }
}

/// Draws [child] as if the screen were [height] points high, as TV boxes
/// report it: on a 1440 or 2160 point monitor the TV layout would be tiny.
class TvModeScale extends StatelessWidget {
  const TvModeScale({super.key, required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  /// What the TV layout is drawn for.
  static const height = 720.0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final size = media.size;
    final scale = enabled && size.height > 0
        ? (size.height / height).clamp(.6, 4.0)
        : 1.0;
    final inner = size / scale;
    // Always the same tree: entering and leaving keeps every page.
    return FittedBox(
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        size: inner.isEmpty ? const Size(1, 1) : inner,
        child: MediaQuery(
          data: scale == 1
              ? media
              : media.copyWith(
                  size: inner,
                  // Pictures are decoded for the real pixels.
                  devicePixelRatio: media.devicePixelRatio * scale,
                  padding: media.padding / scale,
                  viewPadding: media.viewPadding / scale,
                  viewInsets: media.viewInsets / scale,
                ),
          child: child,
        ),
      ),
    );
  }
}
