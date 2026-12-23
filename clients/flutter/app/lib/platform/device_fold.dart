// SPDX-License-Identifier: MPL-2.0
//
// UI-080: the fold of a half-open iPhone Duo. Flutter fills
// MediaQuery.displayFeatures only on Android, so the iOS runner reports the
// fold on the channel `app.kinolune/fold` (ios/Runner/DeviceFold.swift): `get`
// answers it, `changed` brings a new one while the app runs. [FoldMedia] puts
// it into MediaQuery, where Flutter's dialogs, sheets and menus look for it and
// PaFold (pa_design) reads it.

import 'dart:async';
import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The channel of the fold.
const deviceFoldChannel = MethodChannel('app.kinolune/fold');

/// The strip of the fold and the size of the window it was measured in.
typedef FoldStrip = ({Rect bounds, Size window});

/// The fold of the device, live; null while it is flat, closed or has none.
class DeviceFold {
  DeviceFold({MethodChannel? channel, bool? supported})
    : _channel = channel ?? deviceFoldChannel,
      supported = supported ?? (!kIsWeb && Platform.isIOS);

  static final DeviceFold instance = DeviceFold();

  final MethodChannel _channel;

  /// The platform tells about the fold (iOS).
  final bool supported;

  final ValueNotifier<FoldStrip?> fold = ValueNotifier(null);

  bool _started = false;

  /// Reads the fold and listens for changes. Errors leave it null.
  Future<void> start() async {
    if (!supported || _started) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') fold.value = parse(call.arguments);
      return null;
    });
    try {
      fold.value = parse(await _channel.invokeMethod<Object?>('get'));
    } on PlatformException catch (e) {
      debugPrint('device fold: $e');
    } on MissingPluginException {
      // A runner without the channel: no fold.
    }
  }

  /// Left, top, right, bottom, then the width and height of the window.
  static FoldStrip? parse(Object? value) {
    if (value is! List || value.length != 6) return null;
    if (value.any((v) => v is! num)) return null;
    final n = [for (final v in value) (v as num).toDouble()];
    return (
      bounds: Rect.fromLTRB(n[0], n[1], n[2], n[3]),
      window: Size(n[4], n[5]),
    );
  }

  /// [data] with the fold as a display feature. The strip is drawn out to the
  /// edges of the window: Flutter divides the screen only by a feature that
  /// crosses it. A strip of another window size is a moment old (the screen is
  /// changing) and is left out.
  static MediaQueryData media(MediaQueryData data, FoldStrip? strip) {
    if (strip == null) return data;
    final size = data.size;
    if ((strip.window.width - size.width).abs() >= 1 ||
        (strip.window.height - size.height).abs() >= 1) {
      return data;
    }
    final b = strip.bounds;
    final bounds = b.width >= b.height
        ? Rect.fromLTRB(0, b.top, size.width, b.bottom)
        : Rect.fromLTRB(b.left, 0, b.right, size.height);
    return data.copyWith(
      displayFeatures: [
        ...data.displayFeatures,
        DisplayFeature(
          bounds: bounds,
          type: DisplayFeatureType.fold,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ],
    );
  }
}

/// Gives the screens below the fold of the device in [MediaQuery].
class FoldMedia extends StatefulWidget {
  const FoldMedia({super.key, required this.child, this.source});

  final Widget child;

  /// [DeviceFold.instance] when null.
  final DeviceFold? source;

  @override
  State<FoldMedia> createState() => _FoldMediaState();
}

class _FoldMediaState extends State<FoldMedia> {
  DeviceFold get _source => widget.source ?? DeviceFold.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_source.start());
  }

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    // Always the same tree: folding the device keeps every state.
    return ValueListenableBuilder(
      valueListenable: _source.fold,
      builder: (context, strip, child) =>
          MediaQuery(data: DeviceFold.media(data, strip), child: child!),
      child: widget.child,
    );
  }
}
