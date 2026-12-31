// SPDX-License-Identifier: MPL-2.0
//
// How the large picture of a TV changes (DSN-062, docs/design/tv-mode.md 3.3).
// Two sharp pictures never show through each other: half way there would be
// two faces, one through the other. The old one melts into its own soft
// light, the soft light passes into that of the next film, and out of it the
// next picture comes up.
//
// A walk along a row is one going out at its start and one coming up at its
// end. Three presses a second would otherwise have the whole screen pulse
// three times a second; between them there is only the soft light, and its
// brightness changes slowly enough never to be a flash (WCAG 2.3.1).

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';

import '../../theme/kinolune_theme.dart' show KColors, KDensity;
import '../../widgets/artwork.dart';
import '../../widgets/artwork_image.dart';

/// Where in a picture its details are, shares of its height.
typedef TvBand = ({double top, double bottom});

/// The soft light of a picture: no faces and no edges are in it, only where it
/// is bright and of which colour. Worked out once, small, and stretched over
/// the screen.
class TvSoftMap {
  TvSoftMap(this.image, this.light, {this.band, double? peak})
    : peak = peak ?? light;

  final ui.Image image;

  /// The luminance of its lightest place: the eighth of it in each direction.
  final double peak;

  /// Where most of what there is to see stands, shares of the height; null:
  /// an even picture. Not a face, only details: leaves outweigh a smooth
  /// cheek, and «Поднять картинку» is there for those.
  final TvBand? band;

  /// The mean relative luminance, 0…1.
  final double light;

  static const width = 480, height = 270;
  static const _small = 64, _smallHeight = 36;

  /// The last ones: a row is walked there and back.
  static final _kept = <String, Future<TvSoftMap?>>{};
  static const _most = 24;

  static String _keyOf(String? url, String seed) =>
      url == null || url.isEmpty || url.startsWith(kDemoArtScheme)
      ? 'seed:$seed'
      : url;

  /// [of] when it is known already: what is there from the first frame does
  /// not jump in the second.
  static TvSoftMap? peek(String? url, String seed) => _made[_keyOf(url, seed)];
  static final _made = <String, TvSoftMap>{};

  /// Of the picture at [url], else of the one drawn for [seed]. Null when it
  /// cannot be read; it is asked for again the next time then.
  static Future<TvSoftMap?> of(String? url, String seed) {
    final drawn = url == null || url.isEmpty || url.startsWith(kDemoArtScheme);
    final key = _keyOf(url, seed);
    final known = _kept.remove(key);
    if (known != null) return _kept[key] = known;
    // Those thrown out may still be on the screen: the engine frees them.
    if (_kept.length >= _most) {
      _made.remove(_kept.keys.first);
      _kept.remove(_kept.keys.first);
    }
    final made = drawn ? _drawn(seed) : _read(url);
    _kept[key] = made;
    unawaited(
      made.then((map) {
        if (_kept[key] != made) return;
        map == null ? _kept.remove(key) : _made[key] = map;
      }),
    );
    return made;
  }

  static Future<TvSoftMap?> _drawn(String seed) => _soften((canvas) {
    paintGeneratedArt(
      canvas,
      const Size(_small * 1.0, _smallHeight * 1.0),
      seed,
      ArtStyle.backdrop,
    );
  });

  static Future<TvSoftMap?> _read(String url) async {
    final done = Completer<ui.Image?>();
    final stream = ResizeImage(
      artworkSource(url, width: 320),
      width: _small * 2,
      height: _smallHeight * 2,
    ).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (!done.isCompleted) done.complete(info.image.clone());
        info.dispose();
        stream.removeListener(listener);
      },
      onError: (_, _) {
        if (!done.isCompleted) done.complete(null);
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    final image = await done.future;
    if (image == null) return null;
    try {
      return await _soften((canvas) {
        canvas.drawImageRect(
          image,
          Offset.zero & Size(image.width * 1.0, image.height * 1.0),
          const Rect.fromLTWH(0, 0, _small * 1.0, _smallHeight * 1.0),
          Paint()..filterQuality = FilterQuality.medium,
        );
      });
    } finally {
      image.dispose();
    }
  }

  static Future<TvSoftMap?> _soften(void Function(Canvas) paint) async {
    ui.Image? small;
    try {
      small = await _picture(_small, _smallHeight, paint);
      final bytes = await small.toByteData();
      final source = small;
      final soft = await _picture(width, height, (canvas) {
        canvas.drawImageRect(
          source,
          const Rect.fromLTWH(0, 0, _small * 1.0, _smallHeight * 1.0),
          const Rect.fromLTWH(0, 0, width * 1.0, height * 1.0),
          Paint()
            ..filterQuality = FilterQuality.medium
            // Of 6 at the small size.
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: 6 * width / _small,
              sigmaY: 6 * width / _small,
              tileMode: TileMode.clamp,
            ),
        );
      });
      return bytes == null
          ? TvSoftMap(soft, .2)
          : TvSoftMap(
              soft,
              lightOf(bytes),
              band: bandOf(bytes, _small, _smallHeight),
              peak: peakOf(bytes, _small, _smallHeight),
            );
    } catch (e) {
      debugPrint('Soft light not made: $e');
      return null;
    } finally {
      small?.dispose();
    }
  }

  static Future<ui.Image> _picture(
    int w,
    int h,
    void Function(Canvas) paint,
  ) async {
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder));
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
  }

  /// How much of its brightness a picture keeps so as not to dazzle a dark
  /// room (tv-mode.md 3.1): one brighter than 35 % of white comes down to
  /// that, but never by more than 40 %.
  double get kept => light <= brightest ? 1 : math.max(.6, brightest / light);
  static const brightest = .35;

  /// The mean relative luminance of RGBA pixels.
  static double lightOf(ByteData rgba) {
    var sum = 0.0;
    final n = rgba.lengthInBytes ~/ 4;
    for (var i = 0; i < n; i++) {
      sum +=
          .2126 * _linear[rgba.getUint8(i * 4)] +
          .7152 * _linear[rgba.getUint8(i * 4 + 1)] +
          .0722 * _linear[rgba.getUint8(i * 4 + 2)];
    }
    return n == 0 ? 0 : sum / n;
  }

  /// The mean luminance of the lightest of 8 × 6 tiles.
  static double peakOf(ByteData rgba, int w, int h) {
    var most = 0.0;
    for (var ty = 0; ty < 6; ty++) {
      for (var tx = 0; tx < 8; tx++) {
        var sum = 0.0;
        var n = 0;
        for (var y = ty * h ~/ 6; y < (ty + 1) * h ~/ 6; y++) {
          for (var x = tx * w ~/ 8; x < (tx + 1) * w ~/ 8; x++) {
            final i = (y * w + x) * 4;
            sum +=
                .2126 * _linear[rgba.getUint8(i)] +
                .7152 * _linear[rgba.getUint8(i + 1)] +
                .0722 * _linear[rgba.getUint8(i + 2)];
            n++;
          }
        }
        if (n > 0) most = math.max(most, sum / n);
      }
    }
    return most;
  }

  /// The rows with the details of RGBA pixels: from 15 to 85 % of them all.
  static TvBand? bandOf(ByteData rgba, int w, int h) {
    double luma(int x, int y) {
      final i = (y * w + x) * 4;
      return .2126 * rgba.getUint8(i) +
          .7152 * rgba.getUint8(i + 1) +
          .0722 * rgba.getUint8(i + 2);
    }

    final rows = [
      for (var y = 0; y < h; y++)
        [
          for (var x = 1; x < w; x++)
            (luma(x, y) - luma(x - 1, y)).abs() +
                (y == 0 ? 0 : (luma(x, y) - luma(x, y - 1)).abs()),
        ].fold(0.0, (a, b) => a + b),
    ];
    final all = rows.fold(0.0, (a, b) => a + b);
    // Less than one step of 255 between neighbours.
    if (all < w * h) return null;
    double? top, bottom;
    var sum = 0.0;
    for (var y = 0; y < h; y++) {
      sum += rows[y];
      if (sum >= .15 * all) top ??= y / h;
      if (sum >= .85 * all) bottom ??= (y + 1) / h;
    }
    return (top: top ?? 0, bottom: bottom ?? 1);
  }

  static final _linear = [
    for (var i = 0; i < 256; i++)
      i / 255 <= .04045
          ? i / 255 / 12.92
          : math.pow((i / 255 + .055) / 1.055, 2.4).toDouble(),
  ];
}

/// [child], a large picture of a TV, no brighter than [TvSoftMap.kept] lets it
/// be. The same on Home and on the page of the title, or it would change on
/// the way between them. Elsewhere it is only [child].
class TvTamed extends StatefulWidget {
  const TvTamed({
    super.key,
    required this.url,
    required this.seed,
    required this.child,
    this.softOf,
  });

  final String? url;
  final String seed;
  final Widget child;

  /// The soft light of a seed, for tests.
  final Future<TvSoftMap?> Function(String seed)? softOf;

  @override
  State<TvTamed> createState() => _TvTamedState();
}

class _TvTamedState extends State<TvTamed> {
  double _kept = 1;
  bool? _tv;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tv = KDensity.of(context).isTv;
    if (tv == _tv) return;
    _tv = tv;
    _kept = tv ? TvSoftMap.peek(widget.url, widget.seed)?.kept ?? 1 : 1;
    if (tv) unawaited(_measure());
  }

  @override
  void didUpdateWidget(TvTamed oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url == widget.url && oldWidget.seed == widget.seed) return;
    if (_tv ?? false) unawaited(_measure());
  }

  Future<void> _measure() async {
    final url = widget.url, seed = widget.seed;
    final map = await (widget.softOf?.call(seed) ?? TvSoftMap.of(url, seed));
    if (!mounted || widget.url != url || widget.seed != seed) return;
    final kept = map?.kept ?? 1;
    if (kept != _kept && (_tv ?? false)) setState(() => _kept = kept);
  }

  @override
  Widget build(BuildContext context) => DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      // A veil takes light away evenly, and costs nothing when there is none.
      color: _kept >= 1
          ? null
          : KColors.sunken.withValues(
              alpha: 1 - math.pow(_kept, 1 / 2.2).toDouble(),
            ),
    ),
    child: widget.child,
  );
}

/// The large picture [child] of [id]. Another [id] is another picture, changed
/// as the file says. It covers its box: what is under it is not seen.
class TvLargePicture extends StatefulWidget {
  const TvLargePicture({
    super.key,
    required this.id,
    required this.url,
    required this.seed,
    required this.child,
    this.softOf,
  });

  final String id;

  /// What the soft light is of; null: art drawn for [seed].
  final String? url;
  final String seed;

  /// The sharp one, as large as the box.
  final Widget child;

  /// The soft light of an id, for tests.
  final Future<TvSoftMap?> Function(String id)? softOf;

  static const out = Duration(milliseconds: 140);
  static const up = Duration(milliseconds: 220);
  static const pass = Duration(milliseconds: 260);

  /// Without a step for so long the person has stopped; a step sooner than
  /// this after the last one is a walk.
  static const rest = Duration(milliseconds: 350);

  /// The mean brightness of a walk changes no faster, of white a second.
  static const calm = .2;

  @override
  State<TvLargePicture> createState() => TvLargePictureState();
}

class TvLargePictureState extends State<TvLargePicture>
    with TickerProviderStateMixin {
  late final _sharp = AnimationController(vsync: this, value: 1);
  final _soft = _SoftLight();
  Ticker? _ticker;
  Duration _ticked = Duration.zero;
  Timer? _resting, _next;
  bool _walks = false;

  /// What the sharp layer holds, and whose it is.
  late Widget _picture = widget.child;
  late String _of = widget.id;

  /// How much of the sharp picture there is, whose, and how bright the light
  /// under it is (tests).
  double get sharp => _sharp.value;
  String get sharpOf => _of;
  double get light => _soft.light;

  bool get _still => MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    unawaited(_lightUp(first: true));
  }

  @override
  void didUpdateWidget(TvLargePicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget;
    if (old.id == widget.id) {
      // The same one, drawn anew: raised, or its address came.
      if (_of == widget.id) _picture = widget.child;
      if (old.url != widget.url) unawaited(_lightUp());
      return;
    }
    unawaited(_lightUp());
    if (_still) {
      _next?.cancel();
      _show();
      _sharp.value = 1;
      return;
    }
    final walks = _resting?.isActive ?? false;
    _resting?.cancel();
    _resting = Timer(TvLargePicture.rest, _stopped);
    _next?.cancel();
    _walks = walks;
    // From where it has come to: half of a picture goes out twice as fast.
    _sharp.animateTo(0, duration: TvLargePicture.out * _sharp.value).ignore();
    if (!walks) _next = Timer(TvLargePicture.out, _comeUp);
  }

  void _stopped() {
    if (!_walks) return;
    _walks = false;
    _comeUp();
  }

  void _show() {
    _picture = widget.child;
    _of = widget.id;
  }

  /// The picture of now out of its light, once it can be drawn whole.
  Future<void> _comeUp() async {
    if (!mounted) return;
    final id = widget.id;
    _sharp.value = 0;
    setState(_show);
    final url = widget.url;
    if (url != null && url.isNotEmpty && !url.startsWith(kDemoArtScheme)) {
      await precacheImage(
        screenArtworkProvider(
          context,
          url,
          width: decodeWidth(context, MediaQuery.sizeOf(context).width),
        ).first,
        context,
        onError: (_, _) {},
      );
    }
    if (!mounted || widget.id != id || _of != id || _walks) return;
    _sharp.animateTo(1, duration: TvLargePicture.up).ignore();
  }

  Future<void> _lightUp({bool first = false}) async {
    final id = widget.id, url = widget.url;
    final map =
        await (widget.softOf?.call(id) ?? TvSoftMap.of(url, widget.seed));
    // The next step was faster: its light is on the way.
    if (!mounted || map == null || widget.id != id || widget.url != url) return;
    _soft.pass(map);
    if (first || _still) {
      _soft.settle();
      return;
    }
    if (_ticker == null) {
      _ticker = createTicker(_tick);
    } else if (_ticker!.isActive) {
      return;
    }
    _ticked = Duration.zero;
    unawaited(_ticker!.start());
  }

  void _tick(Duration at) {
    final passed = (at - _ticked).inMicroseconds / 1e6;
    _ticked = at;
    if (!_soft.advance(passed, walks: _walks)) _ticker!.stop();
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _resting?.cancel();
    _next?.cancel();
    _sharp.dispose();
    _soft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RepaintBoundary(
        child: CustomPaint(painter: _SoftPainter(_soft, KColors.bgBase)),
      ),
      FadeTransition(
        opacity: _sharp,
        child: KeyedSubtree(key: ValueKey(_of), child: _picture),
      ),
    ],
  );
}

/// The light under the picture: from one map into the next. A new one half way
/// goes on from the blend there is, baked into a map of its own.
class _SoftLight extends ChangeNotifier {
  ui.Image? _from, _baked;
  double _fromLight = 0, _fromKept = 1;
  TvSoftMap? _to;

  /// From [_from] to [_to], 0…1.
  double _t = 1;

  /// The brightness that is shown: that of the blend, but for a walk.
  double light = 0;

  double get _eased => Curves.easeInOut.transform(_t);

  /// The brightness of the maps as they are, and as much of it as is kept.
  double get _raw {
    final to = _to?.light ?? 0;
    return _from == null ? to : _fromLight + (to - _fromLight) * _eased;
  }

  double get _blend {
    final to = _to;
    final next = to == null ? 0.0 : to.light * to.kept;
    if (_from == null) return next;
    final last = _fromLight * _fromKept;
    return last + (next - last) * _eased;
  }

  /// What the colours are multiplied with to be as bright as [light].
  double get gain => _raw < .0005 ? 1 : (light / _raw).clamp(0.0, 4.0);

  void pass(TvSoftMap next) {
    if (identical(next, _to)) return;
    final before = _to;
    if (before != null) {
      if (_t >= 1 || _from == null) {
        _drop();
        _from = before.image;
        _fromLight = before.light;
        _fromKept = before.kept;
      } else {
        final raw = _raw;
        final blend = _blend;
        final baked = _bake();
        _drop();
        _from = _baked = baked;
        _fromLight = raw;
        _fromKept = raw <= 0 ? 1 : blend / raw;
      }
      _t = 0;
    }
    _to = next;
    if (before == null) light = next.light * next.kept;
    notifyListeners();
  }

  void _drop() {
    _baked?.dispose();
    _baked = null;
  }

  ui.Image _bake() {
    final recorder = ui.PictureRecorder();
    paint(
      Canvas(recorder),
      const Rect.fromLTWH(0, 0, TvSoftMap.width * 1.0, TvSoftMap.height * 1.0),
      gained: false,
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(TvSoftMap.width, TvSoftMap.height);
    picture.dispose();
    return image;
  }

  void settle() {
    _t = 1;
    light = _blend;
    notifyListeners();
  }

  /// [seconds] later; false: nothing moves any more.
  bool advance(double seconds, {required bool walks}) {
    if (_t < 1) {
      _t = math.min(
        1,
        _t + seconds * 1000 / TvLargePicture.pass.inMilliseconds,
      );
    }
    final off = _blend - light;
    if (walks) {
      final most = TvLargePicture.calm * seconds;
      light += off.clamp(-most, most);
    } else {
      // At once while it passes by itself; after a walk with the picture.
      light += off * (1 - math.exp(-seconds / .05));
      if ((_blend - light).abs() < .001) light = _blend;
    }
    notifyListeners();
    return _t < 1 || light != _blend;
  }

  void paint(Canvas canvas, Rect box, {bool gained = true}) {
    final to = _to;
    if (to == null) return;
    final g = gained ? gain : 1.0;
    void draw(ui.Image image, double opacity) => canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width * 1.0, image.height * 1.0),
      box,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..color = KColors.bgBase.withValues(alpha: opacity)
        ..colorFilter = (g - 1).abs() < .002
            ? null
            // Luminance is linear, the colours of the canvas are not.
            : ColorFilter.matrix(_scaled(math.pow(g, 1 / 2.2).toDouble())),
    );
    final from = _from;
    if (_t < 1 && from != null) {
      draw(from, 1);
      draw(to.image, _eased);
    } else {
      draw(to.image, 1);
    }
  }

  static List<double> _scaled(double k) => [
    k, 0, 0, 0, 0, //
    0, k, 0, 0, 0,
    0, 0, k, 0, 0,
    0, 0, 0, 1, 0,
  ];

  @override
  void dispose() {
    _drop();
    super.dispose();
  }
}

class _SoftPainter extends CustomPainter {
  _SoftPainter(this.light, this.base) : super(repaint: light);

  final _SoftLight light;
  final Color base;

  @override
  void paint(Canvas canvas, Size size) {
    // Until the first light is known the room is not black.
    if (light._to == null) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = base);
    light.paint(canvas, Offset.zero & size);
  }

  @override
  bool shouldRepaint(_SoftPainter old) =>
      old.light != light || old.base != base;
}
