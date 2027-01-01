// SPDX-License-Identifier: MPL-2.0
//
// TV-005: «Режим ТВ» on a computer (what Steam calls Big Picture): the whole
// app as on a TV box — the top menu, large cards, focus moved with a gamepad
// or the arrows — over the full screen. Turned on and off while the app
// runs; nothing that plays stops.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../platform/form_factor.dart';
import '../services/preferences.dart';
import 'entry/tv_displays.dart';
import 'tv_quality.dart';

/// `kinolune --tv` starts in the TV mode.
const kTvModeArgument = '--tv'; // l10n-ignore

class TvMode extends ChangeNotifier {
  TvMode({
    required this.preferences,
    bool? supported,
    this._fullscreen,
    this.displays,
  }) : supported = supported ?? _desktop {
    displays?.onChanged = () => unawaited(_displaysChanged());
  }

  /// The monitors; null where the system does not tell of them.
  final TvDisplays? displays;

  /// The monitor chosen for the mode, by its id; null: nobody chose yet.
  String? get display => _display;
  String? _display;

  /// UI-088: the system shows the next start at once, where it will be.
  void _tellStart() => unawaited(
    displays?.startsIn(on: onStart.value, display: _display) ?? Future.value(),
  );

  /// Where the window is now because of the mode.
  String? _shownOn;

  Future<void> setDisplay(String id) {
    if (id != _display) {
      _display = id;
      _tellStart();
      notifyListeners();
    }
    return preferences.write(Preferences.tvDisplay, id);
  }

  /// Asks where to show, the first time there is a choice; null: the person
  /// changed their mind.
  Future<String?> Function(List<TvDisplay> displays)? askDisplay;

  /// The television of the mode was switched off: the film waits.
  VoidCallback? onDisplayGone;

  /// The monitors there were when they were last looked at.
  Set<String> _known = const {};

  Future<void> _learnDisplays() async {
    final all = await displays?.list();
    if (all != null) _known = {for (final d in all) d.id};
  }

  Future<void> _displaysChanged() async {
    if (!_on && openOnDevice.value) return _displayCame();
    final shown = _shownOn;
    if (!_on || shown == null) return;
    final now = await displays!.list();
    // An empty answer is no news of a television.
    if (now.isEmpty || now.any((d) => d.id == shown)) return;
    if (!_on || _shownOn != shown) return;
    onDisplayGone?.call();
    set(false);
  }

  Future<void> _displayCame() async {
    final before = _known;
    await _learnDisplays();
    // All of them were away: the computer woke up, nobody brought a television.
    if (_on || !_known.any(before.contains)) return;
    final came = _known.difference(before);
    if (_display == null ? came.isNotEmpty : came.contains(_display)) enter();
  }

  /// A gamepad was just connected.
  void padFound() {
    if (openOnDevice.value) enter();
  }

  Future<void> _moveWindow() async {
    _shownOn = null;
    final wanted = _display;
    if (displays == null || wanted == null) return;
    // Not there today (a television without power): where the window is.
    if (await displays!.moveTo(wanted)) _shownOn = wanted;
  }

  static bool get _desktop =>
      !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  final Preferences preferences;

  /// Only a computer: a TV box is always like this, a phone never.
  final bool supported;

  /// Makes the window fill the screen or not.
  final Future<void> Function(bool on)? _fullscreen;

  /// «Открывать при запуске».
  final ValueNotifier<bool> onStart = ValueNotifier(false);

  /// After how many minutes without the remote the idle screen comes; 0:
  /// never (DSN-074).
  int get ambientMinutes => _ambientMinutes;
  int _ambientMinutes = ambientDefault;
  static const ambientDefault = 5;
  static const ambientChoices = [2, 5, 10, 0];

  Future<void> setAmbientMinutes(int minutes) {
    if (minutes != _ambientMinutes) {
      _ambientMinutes = minutes;
      notifyListeners();
    }
    return preferences.write(
      Preferences.tvAmbientAfter,
      minutes == ambientDefault ? null : '$minutes',
    );
  }

  /// «Размер интерфейса»: how much larger than drawn, one of
  /// [TvModeScale.sizes].
  double get interfaceSize => _interfaceSize;
  double _interfaceSize = 1;

  /// «Главная»: more shelves instead of the large picture.
  final ValueNotifier<bool> denseHome = ValueNotifier(false);

  Future<void> setDenseHome(bool on) {
    denseHome.value = on;
    return preferences.write(Preferences.tvHomeDense, on ? 'true' : null);
  }

  /// «Оживающие кадры»: the large picture of Home comes alive.
  final ValueNotifier<bool> livingStills = ValueNotifier(true);

  Future<void> setLivingStills(bool on) {
    livingStills.value = on;
    return preferences.write(Preferences.tvLivingStills, on ? null : 'false');
  }

  /// DSN-073: «Personal» is a tab of the top bar; otherwise it opens from the
  /// screen of the profiles.
  final ValueNotifier<bool> personalTab = ValueNotifier(false);

  Future<void> setPersonalTab(bool on) {
    personalTab.value = on;
    return preferences.write(Preferences.tvPersonalTab, on ? 'true' : null);
  }

  /// DSN-073: a gamepad or a television that was just connected opens the mode.
  final ValueNotifier<bool> openOnDevice = ValueNotifier(false);

  Future<void> setOpenOnDevice(bool on) async {
    openOnDevice.value = on;
    if (on) unawaited(_learnDisplays());
    await preferences.write(Preferences.tvOpenOnDevice, on ? 'true' : null);
  }

  /// DSN-073: «OK» is the right button of a gamepad, as on some of them, and
  /// Back the lower one.
  final ValueNotifier<bool> padOkRight = ValueNotifier(false);

  Future<void> setPadOkRight(bool right) {
    padOkRight.value = right;
    return preferences.write(Preferences.tvPadOkRight, right ? 'true' : null);
  }

  /// DSN-073: the hints of what the remote can do besides.
  final ValueNotifier<bool> hints = ValueNotifier(true);

  Future<void> setHints(bool on) {
    hints.value = on;
    return preferences.write(Preferences.tvHints, on ? null : 'false');
  }

  /// DSN-075: a line not heard is read after a skip back.
  final ValueNotifier<bool> captionsAfterSkip = ValueNotifier(false);

  Future<void> setCaptionsAfterSkip(bool on) {
    captionsAfterSkip.value = on;
    return preferences.write(
      Preferences.tvCaptionsAfterSkip,
      on ? 'true' : null,
    );
  }

  /// DSN-067: the step to which the picture of a title was raised, by its id.
  final ValueNotifier<Map<String, int>> raised = ValueNotifier(const {});

  /// The highest step there is.
  static const highest = 3;

  Future<void> raise(String id, int step) {
    final all = {...raised.value, id: step.clamp(0, highest)}
      ..removeWhere((_, s) => s == 0);
    raised.value = Map.unmodifiable(all);
    return preferences.write(
      Preferences.tvRaisedPictures,
      all.isEmpty ? null : jsonEncode(all),
    );
  }

  Future<void> _loadRaised() async {
    final saved = await preferences.read(Preferences.tvRaisedPictures);
    if (saved == null) return;
    try {
      raised.value = {
        for (final MapEntry(:key, :value)
            in (jsonDecode(saved) as Map<String, dynamic>).entries)
          if (value is int && value > 0) key: value.clamp(1, highest),
      };
    } catch (e) {
      debugPrint('Raised pictures not read: $e');
    }
  }

  /// How much of the glass and the light this device is able to draw.
  late final quality = TvQuality(preferences, log: debugPrint);

  bool _on = false;
  bool get on => _on;

  /// Reads the setting; [arguments] are those of the process.
  Future<void> load({List<String> arguments = const []}) async {
    // A TV box has the size of the interface too (DSN-061).
    final percent = int.tryParse(
      await preferences.read(Preferences.tvModeSize) ?? '',
    );
    for (final size in TvModeScale.sizes) {
      if (_percent(size) == percent) _interfaceSize = size;
    }
    denseHome.value = await preferences.read(Preferences.tvHomeDense) == 'true';
    livingStills.value =
        await preferences.read(Preferences.tvLivingStills) != 'false';
    captionsAfterSkip.value =
        await preferences.read(Preferences.tvCaptionsAfterSkip) == 'true';
    personalTab.value =
        await preferences.read(Preferences.tvPersonalTab) == 'true';
    hints.value = await preferences.read(Preferences.tvHints) != 'false';
    await _loadRaised();
    await quality.load();
    final ambient = int.tryParse(
      await preferences.read(Preferences.tvAmbientAfter) ?? '',
    );
    if (ambientChoices.contains(ambient)) _ambientMinutes = ambient!;
    if (!supported) return;
    _display = await preferences.read(Preferences.tvDisplay);
    onStart.value = await preferences.read(Preferences.tvModeOnStart) == 'true';
    padOkRight.value =
        await preferences.read(Preferences.tvPadOkRight) == 'true';
    openOnDevice.value =
        await preferences.read(Preferences.tvOpenOnDevice) == 'true';
    if (openOnDevice.value) unawaited(_learnDisplays());
    _tellStart();
    if (onStart.value || arguments.contains(kTvModeArgument)) set(true);
  }

  /// Hides the change of the window and of the layout (DSN-063): runs what it
  /// is given when nothing can be seen. Null: the change is seen.
  Future<void> Function(Future<void> Function() change)? curtain;
  bool _changing = false;

  /// The window did not go full screen; the mode is there all the same.
  VoidCallback? onNoFullscreen;

  /// Told with the first frame of a change the person asked for, before
  /// anything of it is seen: into the mode or out of it.
  void Function(bool entering)? onChange;

  /// At once, with nothing to hide it: the start of the app.
  void set(bool on) => unawaited(_set(on));

  Future<void> _set(bool on) async {
    if (!supported || on == _on) return;
    _on = on;
    // The focus is always seen, as on a TV; here, before anything builds.
    FocusManager.instance.highlightStrategy = on
        ? FocusHighlightStrategy.alwaysTraditional
        : FocusHighlightStrategy.automatic;
    notifyListeners();
    try {
      if (on && displays != null) {
        await _moveWindow();
        if (!_on) return;
      }
      await _fullscreen?.call(on);
      if (!on) {
        _shownOn = null;
        await displays?.back();
      }
    } catch (e) {
      debugPrint('TV mode: window: $e');
      if (on && _on) onNoFullscreen?.call();
    }
  }

  /// In or out; a press while it changes is not a second one.
  void toggle() {
    final hide = curtain;
    if (hide == null) {
      onChange?.call(!_on);
      return set(!_on);
    }
    if (_changing || !supported) return;
    _changing = true;
    final to = !_on;
    unawaited(
      _askFirst(to)
          .then((go) {
            if (!go) return null;
            onChange?.call(to);
            return hide(() => _set(to));
          })
          .whenComplete(() => _changing = false),
    );
  }

  /// Whether to go on: false when the question was closed without an answer.
  Future<bool> _askFirst(bool entering) {
    final ask = askDisplay;
    if (!entering || ask == null || displays == null || _display != null) {
      return SynchronousFuture(true);
    }
    return displays!.list().then((all) async {
      if (all.length < 2) return true;
      final id = await ask(all);
      if (id == null) return false;
      await setDisplay(id);
      return true;
    });
  }

  Future<void> setOnStart(bool value) {
    onStart.value = value;
    _tellStart();
    return preferences.write(Preferences.tvModeOnStart, value ? 'true' : null);
  }

  /// Asked for from outside: a second start with [kTvModeArgument].
  void enter() {
    if (!_on) toggle();
  }

  static int _percent(double size) => (size * 100).round();

  Future<void> setInterfaceSize(double size) {
    if (size != _interfaceSize) {
      _interfaceSize = size;
      notifyListeners();
    }
    return preferences.write(
      Preferences.tvModeSize,
      size == 1 ? null : '${_percent(size)}',
    );
  }

  /// How the app looks now on a device that is [own] by itself.
  FormFactor formFactor(FormFactor own) => _on ? FormFactor.tv : own;

  @override
  void dispose() {
    onStart.dispose();
    raised.dispose();
    livingStills.dispose();
    captionsAfterSkip.dispose();
    denseHome.dispose();
    personalTab.dispose();
    openOnDevice.dispose();
    padOkRight.dispose();
    hints.dispose();
    quality.dispose();
    super.dispose();
  }
}

/// Draws [child] on the canvas the TV layout is made for, 960 by 540 points
/// as TV boxes report it, and enlarges it to the screen: on a 1440 or 2160
/// point monitor the TV layout would be tiny.
///
/// The smaller side decides (BUG-257): the canvas is never narrower than
/// [width] or lower than [height] at the normal size, and what is left of a
/// wide or a tall screen is more room for the page.
class TvModeScale extends StatelessWidget {
  const TvModeScale({
    super.key,
    required this.enabled,
    this.interfaceSize = 1,
    required this.child,
  });

  final bool enabled;

  /// One of [sizes]; the canvas gets as much smaller.
  final double interfaceSize;
  final Widget child;

  /// What the TV layout is drawn for: half of the 1920 by 1080 the
  /// `density/tv` tokens are in (`KDensity.tv`).
  static const width = 960.0, height = 540.0;

  /// «Размер интерфейса».
  static const sizes = [1.0, 1.15, 1.3];

  /// The large text of the system and the size of the interface together
  /// make the text no larger than this.
  static const maxText = 1.5;

  /// How much larger than its canvas the interface is on [screen].
  static double scaleOn(Size screen, [double interfaceSize = 1]) =>
      (math.min(screen.width / width, screen.height / height) * interfaceSize)
          .clamp(.5, 16.0);

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final size = media.size;
    final scale = enabled && !size.isEmpty ? scaleOn(size, interfaceSize) : 1.0;
    final inner = size / scale;
    // Always the same tree: entering and leaving keeps every page.
    return FittedBox(
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        size: inner.isEmpty ? const Size(1, 1) : inner,
        child: MediaQuery(
          data: !enabled
              ? media
              : media.copyWith(
                  size: inner,
                  // Pictures are decoded for the real pixels.
                  devicePixelRatio: media.devicePixelRatio * scale,
                  padding: media.padding / scale,
                  viewPadding: media.viewPadding / scale,
                  viewInsets: media.viewInsets / scale,
                  textScaler: media.textScaler.clamp(
                    maxScaleFactor: maxText / interfaceSize,
                  ),
                ),
          child: child,
        ),
      ),
    );
  }
}
