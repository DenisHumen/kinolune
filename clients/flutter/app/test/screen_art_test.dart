// SPDX-License-Identifier: MPL-2.0
//
// BUG-260: a picture over the whole width of a big screen comes in full
// size; a phone, a device with little memory, a small window and every other
// picture download what they did before. The server and the core's cache are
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

/// The rules of `pa-imagecache` for one TMDB backdrop, with a log.
class _Server implements ArtworkCache {
  _Server(this.file);

  final String file;

  /// Sizes in the order they were downloaded.
  final downloads = <String>[];
  final _disk = <String>{};

  /// Set: the full size does not come until it completes.
  Completer<void>? slow;

  /// The full size cannot be had.
  bool broken = false;

  static String _ready(int? width) => switch (width) {
    null => 'w1280',
    <= 300 => 'w300',
    <= 780 => 'w780',
    _ => 'w1280',
  };

  String _get(String size) {
    if (_disk.add(size)) downloads.add(size);
    return file;
  }

  @override
  String? cached(String url, {int? width}) =>
      _disk.any((s) => s != 'original') ? file : null;

  @override
  Future<String?> resolve(String url, {int? width}) async =>
      _get(url.startsWith('${_tmdb}original/') ? 'original' : _ready(width));

  @override
  String? cachedScreen(String url, {required int width}) =>
      _disk.contains(width > 1280 ? 'original' : _ready(width)) ? file : null;

  @override
  Future<String?> resolveScreen(String url, {required int width}) async {
    if (width <= 1280) return resolve(url, width: width);
    await slow?.future;
    return broken ? null : _get('original');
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
    tmp.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
    }
  }

  /// Shows [child] in the upper 60 % of a screen of [physical] pixels.
  Future<void> show(
    WidgetTester t,
    Size physical, {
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
    addTearDown(t.view.reset);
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
    await settle(t);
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
