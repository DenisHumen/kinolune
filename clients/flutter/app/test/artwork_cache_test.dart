// SPDX-License-Identifier: MPL-2.0
//
// LIB-013 in the app: remote artwork goes through the core's disk cache in
// the size on screen and falls back to the placeholder when it cannot be
// had (offline and not cached).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/artwork_image.dart';
import 'package:material_ui/material_ui.dart';

/// 1×1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

class _FakeCache implements ArtworkCache {
  _FakeCache(this.path);

  /// What every URL resolves to; `null` = offline and not cached.
  String? path;
  final requests = <(String, int?)>[];

  @override
  String? cached(String url, {int? width}) => null;

  @override
  Future<String?> resolve(String url, {int? width}) async {
    requests.add((url, width));
    return path;
  }

  @override
  String? cachedScreen(String url, {required int width}) => null;

  @override
  Future<String?> resolveScreen(String url, {required int width}) async => null;
}

const _url = 'https://image.tmdb.org/t/p/w500/poster.jpg';

Future<ImageInfo> _load(ImageProvider provider) {
  final done = Completer<ImageInfo>();
  provider
      .resolve(ImageConfiguration.empty)
      .addListener(
        ImageStreamListener(
          (info, _) => done.complete(info),
          onError: (e, _) => done.completeError(e),
        ),
      );
  return done.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late String file;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('kinolune_art_');
    file = '${tmp.path}/poster.png';
    File(file).writeAsBytesSync(_png);
  });
  tearDown(() {
    appArtworkCache = null;
    tmp.deleteSync(recursive: true);
  });

  test('providers: cache for remote art, files for local art', () {
    final cache = _FakeCache(file);
    final cached = artworkProvider(_url, width: 256, cache: cache);
    expect(cached, isA<ResizeImage>());
    expect(
      (cached as ResizeImage).imageProvider,
      CachedArtworkImage(cache, _url, width: 256),
    );
    expect(artworkProvider(_url), isA<NetworkImage>());
    expect(artworkProvider('/m/poster.jpg'), isA<FileImage>());
    expect(
      (artworkProvider('file:///m/a%20b.jpg') as FileImage).file.path,
      Uri.parse('file:///m/a%20b.jpg').toFilePath(),
    );
  });

  test('local art of network sources bypasses the disk cache', () {
    // LIB-019: the core's stream proxy, with a per-process token.
    const proxied = 'http://127.0.0.1:40123/token/3/Movies/poster.jpg';
    final cache = _FakeCache(file);
    expect(artworkProvider(proxied, cache: cache), isA<LoopbackArtworkImage>());
    expect(
      (artworkProvider(
        proxied,
        width: 256,
        cache: cache,
      ) as ResizeImage).imageProvider,
      isA<LoopbackArtworkImage>(),
    );
    expect(isLoopbackUrl(proxied), isTrue);
    expect(isLoopbackUrl('http://localhost:1/x'), isTrue);
    expect(isLoopbackUrl(_url), isFalse);
    expect(isLoopbackUrl('https://127.0.0.1/x'), isFalse);
  });

  testWidgets('decode width follows the layout and pixel ratio', (
    tester,
  ) async {
    int? width;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(devicePixelRatio: 2),
        child: Builder(
          builder: (context) {
            width = decodeWidth(context, 150);
            return const SizedBox();
          },
        ),
      ),
    );
    // 300 px rounded up to a multiple of 64.
    expect(width, 320);
  });

  test('a cached file is decoded; offline without a copy fails', () async {
    final cache = _FakeCache(file);
    final info = await _load(CachedArtworkImage(cache, _url, width: 128));
    expect(info.image.width, 1);
    expect(cache.requests, [(_url, 128)]);

    final offline = _FakeCache(null);
    await expectLater(
      _load(CachedArtworkImage(offline, '$_url?offline', width: 128)),
      throwsA(isA<StateError>()),
    );
  });

  testWidgets('Artwork asks the cache for the size on screen', (tester) async {
    final cache = _FakeCache(null);
    appArtworkCache = cache;
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 100,
            height: 150,
            child: Artwork(url: _url, seed: 'x', style: ArtStyle.poster),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(cache.requests, hasLength(1));
    final (url, width) = cache.requests.single;
    expect(url, _url);
    expect(width, isNotNull);
    expect(width! % 64, 0);
    // Not available: the brand placeholder.
    expect(find.byType(BrandPlaceholder), findsOneWidget);
  });

  group('BUG-807: a picture that failed', () {
    Future<void> show(
      WidgetTester tester,
      String url, {
      bool wholeScreen = false,
    }) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 100,
            height: 150,
            child: Artwork(
              url: url,
              seed: 'x',
              style: ArtStyle.poster,
              wholeScreen: wholeScreen,
            ),
          ),
        ),
      ),
    );

    /// Lets the file be read and decoded, without moving the clock; on a busy
    /// machine for as long as [until] needs.
    Future<void> load(WidgetTester tester, {bool Function()? until}) async {
      bool waits() => until != null && !until();
      for (var i = 0; i < 10 || i < 500 && waits(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    for (final wholeScreen in [false, true]) {
      testWidgets(
        'comes when the network is back, whole screen: $wholeScreen',
        (tester) async {
          addTearDown(imageCache.clear);
          final cache = appArtworkCache = _FakeCache(null);
          await show(tester, _url, wholeScreen: wholeScreen);
          await load(tester);
          expect(cache.requests, hasLength(1));
          // A rebuild is not another failure.
          await show(tester, _url, wholeScreen: wholeScreen);
          await tester.pump(const Duration(seconds: 2));
          expect(cache.requests, hasLength(1));
          await tester.pump(const Duration(seconds: 1));
          expect(cache.requests, hasLength(2));
          await load(tester);
          // The pauses grow.
          await tester.pump(const Duration(seconds: 9));
          expect(cache.requests, hasLength(2));

          cache.path = file;
          await tester.pump(const Duration(seconds: 1));
          expect(cache.requests, hasLength(3));
          // No empty card while it loads.
          expect(find.byType(BrandPlaceholder), findsOneWidget);
          final placeholder = find.byType(BrandPlaceholder);
          await load(tester, until: () => placeholder.evaluate().isEmpty);
          expect(placeholder, findsNothing);
          await tester.pump(const Duration(minutes: 5));
          expect(cache.requests, hasLength(3));
        },
      );
    }

    testWidgets('is not asked for after the card is gone', (tester) async {
      addTearDown(imageCache.clear);
      final cache = appArtworkCache = _FakeCache(null);
      await show(tester, _url);
      await load(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 5));
      expect(cache.requests, hasLength(1));
    });

    testWidgets('another address starts from the first pause', (tester) async {
      addTearDown(imageCache.clear);
      final cache = appArtworkCache = _FakeCache(null);
      await show(tester, _url);
      await load(tester);
      await tester.pump(const Duration(seconds: 2));
      await show(tester, '$_url?next');
      await load(tester);
      expect(cache.requests, hasLength(2));
      await tester.pump(const Duration(seconds: 2));
      expect(cache.requests, hasLength(2));
      await tester.pump(const Duration(seconds: 1));
      expect(cache.requests.map((r) => r.$1), [
        _url,
        '$_url?next',
        '$_url?next',
      ]);
    });

    testWidgets('a missing file is not tried again', (tester) async {
      await show(tester, '${tmp.path}/none.jpg');
      final placeholder = find.byType(BrandPlaceholder);
      await load(tester, until: () => placeholder.evaluate().isNotEmpty);
      expect(placeholder, findsOneWidget);
      final key = tester.widget<Image>(find.byType(Image)).key;
      await tester.pump(const Duration(minutes: 5));
      expect(tester.widget<Image>(find.byType(Image)).key, key);
    });
  });
}
