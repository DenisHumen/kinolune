// SPDX-License-Identifier: MPL-2.0
//
// BUG-260: a picture over the whole width of a big screen comes in full
// size; a phone, a tablet, a device with little memory, a small window and
// every other picture download what they did before. The server and the core's cache are
// played by [_Server]: it writes down what is downloaded.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/artwork_image.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlassSettings, PaPerformanceProfile;

/// 1×1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

const _tmdb = 'https://image.tmdb.org/t/p/';
const _backdrop = '${_tmdb}w1280/b.jpg';

/// The rules of `pa-imagecache` for TMDB backdrops, with a log.
class _Server implements ArtworkCache {
  _Server(this.file);

  final String file;

  /// Sizes in the order they were downloaded.
  final downloads = <String>[];

  /// Titles whose full size was asked for, downloaded or not.
  final asked = <String>[];

  /// Ready sizes on disk: `<title>/<size>`.
  final _disk = <String>{};

  /// Width of the file made of a title's original.
  final _copies = <String, int>{};

  /// Set: the full size does not come until it completes.
  Completer<void>? slow;

  /// The full size cannot be had.
  bool broken = false;

  static String _title(String url) => url.split('/').last;
  static bool _original(String url) => url.startsWith('${_tmdb}original/');

  static String _ready(int? width) => switch (width) {
    null => 'w1280',
    <= 300 => 'w300',
    <= 780 => 'w780',
    _ => 'w1280',
  };

  @override
  String? cached(String url, {int? width}) =>
      (_original(url)
          ? _copies.containsKey(_title(url))
          : _disk.any((s) => s.startsWith('${_title(url)}/')))
      ? file
      : null;

  @override
  Future<String?> resolve(String url, {int? width}) async {
    if (_original(url)) return resolveScreen(url, width: 4000);
    if (_disk.add('${_title(url)}/${_ready(width)}')) {
      downloads.add(_ready(width));
    }
    return file;
  }

  @override
  String? cachedScreen(String url, {required int width}) =>
      (width > 1280 || _original(url)
          ? (_copies[_title(url)] ?? 0) >= width
          : _disk.contains('${_title(url)}/${_ready(width)}'))
      ? file
      : null;

  @override
  Future<String?> resolveScreen(String url, {required int width}) async {
    if (width <= 1280) return resolve(url, width: width);
    asked.add(_title(url));
    await slow?.future;
    // As the core: not the ready size in its place.
    if (broken) return null;
    downloads.add('original');
    _copies[_title(url)] = width <= 1920
        ? 1920
        : width <= 2560
        ? 2560
        : 1 << 20;
    return file;
  }
}

void main() {
  late Directory tmp;
  late _Server server;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('kinolune_screen_art_');
    final file = File('${tmp.path}/b.png')..writeAsBytesSync(_png);
    appArtworkCache = server = _Server(file.path);
  });
  tearDown(() {
    appArtworkCache = null;
    mayDownloadFullSize = () => true;
    tmp.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester t) async {
    // Longer than [kFullSizeDelay]; on a busy machine the file is read and
    // decoded later than that.
    for (
      var i = 0;
      i < 12 || (i < 200 && imageCache.pendingImageCount > 0);
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(const Duration(milliseconds: 40));
    }
  }

  HeroArt hero(String title) =>
      HeroArt(backdropUrl: '${_tmdb}w1280/$title', posterUrl: null, seed: 'x');

  /// Shows [child] in the upper 60 % of a window of [physical] pixels, on a
  /// display of that size or of [display].
  Future<void> show(
    WidgetTester t,
    Size physical, {
    Size? display,
    bool wait = true,
    double dpr = 1,
    FormFactor form = FormFactor.desktop,
    PaPerformanceProfile performance = PaPerformanceProfile.full,
    Widget child = const HeroArt(
      backdropUrl: _backdrop,
      posterUrl: null,
      seed: 'x',
    ),
  }) async {
    t.view.physicalSize = physical;
    t.view.devicePixelRatio = dpr;
    t.view.display.size = display ?? physical;
    addTearDown(t.view.reset);
    addTearDown(t.view.display.reset);
    addTearDown(imageCache.clear);
    await t.pumpWidget(
      MaterialApp(
        theme: buildKinoluneTheme(form),
        home: FormFactorScope(
          formFactor: form,
          child: PaGlassSettings(
            performance: performance,
            child: Align(
              alignment: Alignment.topCenter,
              child: FractionallySizedBox(heightFactor: .6, child: child),
            ),
          ),
        ),
      ),
    );
    if (wait) await settle(t);
  }

  /// Whether the picture on screen is the one made for the whole screen.
  bool sharp(WidgetTester t) {
    final image = t.widget<Image>(find.byType(Image)).image as ResizeImage;
    return (image.imageProvider as CachedArtworkImage).screen;
  }

  for (final (name, size, dpr, form, sizes) in [
    ('phone', const Size(1170, 2532), 3.0, FormFactor.phone, ['w1280']),
    (
      'phone on its side',
      const Size(2532, 1170),
      3.0,
      FormFactor.phone,
      ['w1280'],
    ),
    ('tablet', const Size(2732, 2048), 2.0, FormFactor.phone, ['w1280']),
    ('small window', const Size(1280, 800), 1.0, FormFactor.desktop, ['w1280']),
    (
      '1080p computer',
      const Size(1920, 1080),
      1.0,
      FormFactor.desktop,
      ['w1280', 'original'],
    ),
    (
      '4K computer',
      const Size(3840, 2160),
      2.0,
      FormFactor.desktop,
      ['w1280', 'original'],
    ),
    (
      '4K TV',
      const Size(3840, 2160),
      4.0,
      FormFactor.tv,
      ['w1280', 'original'],
    ),
  ]) {
    testWidgets('$name downloads $sizes', (t) async {
      await show(t, size, dpr: dpr, form: form);
      expect(server.downloads, sizes);
      if (sizes.length > 1) expect(sharp(t), isTrue);
      // Shown again: nothing more, and the sharp one at once.
      await t.pumpWidget(const SizedBox());
      imageCache.clear();
      await show(t, size, dpr: dpr, form: form);
      expect(server.downloads, sizes);
    });
  }

  testWidgets('a device with little memory keeps the ready size', (t) async {
    await show(
      t,
      const Size(3840, 2160),
      dpr: 4,
      form: FormFactor.tv,
      performance: PaPerformanceProfile.reduced,
    );
    expect(server.downloads, ['w1280']);
  });

  testWidgets('a card never asks for the full size, even on 4K', (t) async {
    await show(
      t,
      const Size(3840, 2160),
      child: const Artwork(url: _backdrop, seed: 'x', style: ArtStyle.backdrop),
    );
    expect(server.downloads, ['w1280']);
  });

  testWidgets('the card shows at once and gives way to the full size', (
    t,
  ) async {
    await server.resolve(_backdrop, width: 700);
    final slow = server.slow = Completer<void>();
    await show(t, const Size(3840, 2160));
    // Nothing between the size on disk and the full one is downloaded.
    expect(server.downloads, ['w780']);
    expect(sharp(t), isFalse);
    slow.complete();
    await settle(t);
    expect(server.downloads, ['w780', 'original']);
    expect(sharp(t), isTrue);
  });

  testWidgets('without the full size the ready one stays', (t) async {
    server.broken = true;
    await show(t, const Size(3840, 2160));
    expect(server.downloads, ['w1280']);
    expect(sharp(t), isFalse);
    expect(find.byType(BrandPlaceholder), findsNothing);
    expect(t.takeException(), isNull);
    // The failure is not remembered: the next visit asks again.
    await t.pumpWidget(const SizedBox());
    server.broken = false;
    await show(t, const Size(3840, 2160));
    expect(server.downloads, ['w1280', 'original']);
    expect(sharp(t), isTrue);
  });

  testWidgets('no full size over mobile data, unless it is on disk', (t) async {
    mayDownloadFullSize = () => false;
    await show(t, const Size(3840, 2160));
    expect(server.asked, isEmpty);
    expect(sharp(t), isFalse);
    await server.resolveScreen(_backdrop, width: 3840);
    await t.pumpWidget(const SizedBox());
    await show(t, const Size(3840, 2160));
    expect(sharp(t), isTrue);
  });

  testWidgets('a growing window does not download the original again', (
    t,
  ) async {
    const display = Size(3840, 2160);
    for (final width in [1400.0, 1920.0, 2560.0, 3840.0]) {
      await show(t, Size(width, 1200), display: display);
      expect(sharp(t), isTrue, reason: '$width');
    }
    expect(server.asked, ['b.jpg']);
  });

  testWidgets('walking past titles downloads no originals', (t) async {
    for (var i = 0; i < 5; i++) {
      await show(t, const Size(3840, 2160), wait: false, child: hero('$i.jpg'));
      await t.pump(const Duration(milliseconds: 200));
    }
    await settle(t);
    expect(server.asked, ['4.jpg']);
  });

  testWidgets('two originals at a time, those left behind are dropped', (
    t,
  ) async {
    final slow = server.slow = Completer<void>();
    for (var i = 0; i < 5; i++) {
      await show(t, const Size(3840, 2160), child: hero('$i.jpg'));
    }
    expect(server.asked, ['0.jpg', '1.jpg']);
    slow.complete();
    await settle(t);
    expect(server.asked, ['0.jpg', '1.jpg', '4.jpg']);
    expect(sharp(t), isTrue);
  });

  testWidgets('only the last two whole-screen pictures stay decoded', (
    t,
  ) async {
    final keys = <Object>[];
    for (var i = 0; i < 4; i++) {
      await show(t, const Size(3840, 2160), child: hero('$i.jpg'));
      expect(sharp(t), isTrue);
      final image = t.widget<Image>(find.byType(Image)).image;
      keys.add(await image.obtainKey(ImageConfiguration.empty));
    }
    await t.pumpWidget(const SizedBox());
    expect(
      [for (final k in keys) imageCache.containsKey(k)],
      [false, false, true, true],
    );
  });

  testWidgets('the still of an episode is downloaded once', (t) async {
    await show(
      t,
      const Size(3840, 2160),
      child: const HeroArt(
        backdropUrl: '${_tmdb}original/still.jpg',
        posterUrl: null,
        seed: 'x',
      ),
    );
    expect(server.downloads, ['original']);
    expect(sharp(t), isTrue);
  });

  testWidgets('the still of an episode stays offline on a wider screen', (
    t,
  ) async {
    const still = HeroArt(
      backdropUrl: '${_tmdb}original/still.jpg',
      posterUrl: null,
      seed: 'x',
    );
    await show(t, const Size(1920, 1080), child: still);
    await t.pumpWidget(const SizedBox());
    imageCache.clear();
    server.broken = true;
    await show(t, const Size(2560, 1440), child: still);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(BrandPlaceholder), findsNothing);
    expect(sharp(t), isFalse);
    // Online again: the wider one comes.
    await t.pumpWidget(const SizedBox());
    server.broken = false;
    await show(t, const Size(2560, 1440), child: still);
    expect(sharp(t), isTrue);
    expect(server.downloads, ['original', 'original']);
  });

  testWidgets('a large still of a trailer is sharp too', (t) async {
    await show(
      t,
      const Size(3840, 2160),
      child: const Artwork(
        url: _backdrop,
        seed: 'x',
        style: ArtStyle.backdrop,
        wholeScreen: true,
      ),
    );
    expect(server.downloads, ['w1280', 'original']);
    expect(sharp(t), isTrue);
  });
}
