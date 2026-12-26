// SPDX-License-Identifier: MPL-2.0
//
// SUB-042: a file of the person as the small square photo of the account.
//   flutter test test/photo_square_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/photo_square.dart';

/// 608×400 lying, left half red, right half blue, EXIF orientation 6: seen,
/// it stands, red above blue.
final _turned = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/4QAiRXhpZgAATU0AKgAAAAgAAQESAAMAAAABAAYAAAAA'
  'AAD/2wBDABQODxIPDRQSEBIXFRQYHjIhHhwcHj0sLiQySUBMS0dARkVQWnNiUFVtVkVGZIhl'
  'bXd7gYKBTmCNl4x9lnN+gXz/2wBDARUXFx4aHjshITt8U0ZTfHx8fHx8fHx8fHx8fHx8fHx8'
  'fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHx8fHz/wAARCAGQAmADASIAAhEBAxEB/8QA'
  'FQABAQAAAAAAAAAAAAAAAAAAAAX/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFwEBAQEBAAAA'
  'AAAAAAAAAAAAAAYHBf/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AJQDnrAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABMAaAhwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAFMBn64AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAATAGgIcAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAABTAZ+uAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEwBoCHAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAAUwGfrgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABMAa'
  'AhwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFMBn64AAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAATAGgIcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABTAZ+uAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAEwBoCHAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAUwGfrgAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAABMAaAhwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'FMBn64AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAATAGgIcAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAABTAZ+uAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEwBoCHAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAUwGfrgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABMAaAhwA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFMBn64AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAATAGgIcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABTAZ+uAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAEwBoCHAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAUwGfrgAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAABMAaAhwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFMBn'
  '64AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAATAGgIcAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAABTAZ+uAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEwBoCHAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAUwGfrgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABMAaAhwAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFMBn64AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'TAGgIcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABTAZ+uAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAEwBoCHAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAUwGfrgAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAABMAaAhwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFMBn64AA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAATAGgIcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAABTAZ+uAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEwBoCHAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAUwGfrgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABMAaAhwAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAAAAAAAAAAFMBn64AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAATAGg'
  'IcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABTAZ+uAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  'AAAAAAAEwBoCHAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAUwGfrgAAAAAAAAAAAAAAAAA'
  'AAAAAAAAAAAAAAAAAABMAaAhwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAH//Z',
);

/// Notes what the file window was asked to show; nothing is chosen in it.
class _Window extends FilePickerPlatform {
  FileType? type;
  List<String>? extensions;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    this.type = type;
    extensions = allowedExtensions;
    return null;
  }
}

/// A PNG of [w]×[h] drawn by [draw].
Future<Uint8List> _png(int w, int h, void Function(ui.Canvas c) draw) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final image = await recorder.endRecording().toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void _box(ui.Canvas c, double x, double y, double w, double h, int argb) => c
    .drawRect(ui.Rect.fromLTWH(x, y, w, h), ui.Paint()..color = ui.Color(argb));

/// The pixels of [png], which must be [kPhotoSide] square and opaque.
Future<int Function(int x, int y)> _look(Uint8List png) async {
  expect(png.take(4), [0x89, 0x50, 0x4E, 0x47]);
  expect(png.length, lessThanOrEqualTo(kPhotoSendLimit));
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  expect((image.width, image.height), (kPhotoSide, kPhotoSide));
  final data = (await image.toByteData())!;
  for (var i = 3; i < data.lengthInBytes; i += 4) {
    if (data.getUint8(i) != 255) fail('not opaque at ${i ~/ 4}');
  }
  return (x, y) => data.getUint32((y * kPhotoSide + x) * 4) >> 8;
}

Matcher _near(int rgb) => predicate<int>((v) {
  for (final shift in [16, 8, 0]) {
    if (((v >> shift & 255) - (rgb >> shift & 255)).abs() > 12) return false;
  }
  return true;
}, 'near ${rgb.toRadixString(16)}');

const _red = 0xFF0000, _blue = 0x0000FF, _white = 0xFFFFFF, _green = 0x00FF00;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Matcher fails(PhotoProblem p) =>
      throwsA(isA<PhotoException>().having((e) => e.problem, 'problem', p));

  test('a photo its EXIF turns stands as it is seen', () async {
    final at = await _look(await squarePhoto(_turned));
    for (final x in [8, 190, 376]) {
      expect(at(x, 8), _near(_red));
      expect(at(x, 180), _near(_red));
      expect(at(x, 204), _near(_blue));
      expect(at(x, 376), _near(_blue));
    }
  });

  test('what is transparent becomes white', () async {
    final at = await _look(
      await squarePhoto(
        await _png(500, 500, (c) => _box(c, 125, 125, 250, 250, 0xFFFF0000)),
      ),
    );
    expect(at(10, 10), _white);
    expect(at(192, 192), _near(_red));
  });

  test('of a wide panorama the middle, not squeezed', () async {
    final at = await _look(
      await squarePhoto(
        await _png(4000, 500, (c) {
          _box(c, 0, 0, 4000, 500, 0xFF0000FF);
          _box(c, 1750, 0, 500, 500, 0xFF00FF00);
        }),
      ),
    );
    for (final (x, y) in [(4, 4), (379, 4), (4, 379), (379, 379)]) {
      expect(at(x, y), _near(_green));
    }
  });

  test('a tall and a tiny picture fill the square too', () async {
    for (final (w, h) in [(500, 3000), (3, 2), (1, 1)]) {
      final at = await _look(
        await squarePhoto(
          await _png(
            w,
            h,
            (c) => c.drawColor(const ui.Color(0xFF0000FF), ui.BlendMode.src),
          ),
        ),
      );
      expect(at(192, 192), _near(_blue), reason: '$w x $h');
      expect(at(2, 2), _near(_blue), reason: '$w x $h');
    }
  });

  test('a busy picture stays small enough to send', () async {
    final noise = Uint8List(800 * 800 * 4);
    var seed = 1;
    for (var i = 0; i < noise.length; i++) {
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
      noise[i] = i % 4 == 3 ? 255 : seed >> 16;
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(noise);
    final raw = ui.ImageDescriptor.raw(
      buffer,
      width: 800,
      height: 800,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final image = (await (await raw.instantiateCodec()).getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    expect(png!.lengthInBytes, greaterThan(kPhotoSendLimit));
    await _look(await squarePhoto(png.buffer.asUint8List()));
  });

  test('a file that is no picture says so', () async {
    final whole = await _png(400, 400, (c) => _box(c, 0, 0, 9, 9, 0xFF00FF00));
    for (final bad in [
      Uint8List(0),
      utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>'),
      // The start of a HEIC file without its picture.
      Uint8List.fromList([
        0,
        0,
        0,
        24,
        ...ascii.encode('ftypheic'),
        0,
        0,
        0,
        0,
      ]),
      Uint8List.sublistView(whole, 0, 20),
    ]) {
      await expectLater(squarePhoto(bad), fails(PhotoProblem.unreadable));
    }
  });

  test('too many pixels are refused before they are decoded', () async {
    final file = await _png(500, 400, (c) {});
    await expectLater(
      squarePhoto(file, pixelLimit: 500 * 400 - 1),
      fails(PhotoProblem.tooLarge),
    );
    await squarePhoto(file, pixelLimit: 500 * 400);
  });

  test('a file is read up to the limit', () async {
    Stream<List<int>> parts() => Stream.fromIterable([
      [1, 2, 3],
      [4, 5],
    ]);
    expect(await readPhoto(parts(), limit: 5), [1, 2, 3, 4, 5]);
    await expectLater(
      readPhoto(parts(), limit: 4),
      fails(PhotoProblem.tooLarge),
    );
    await expectLater(
      readPhoto(File('no/such/file').openRead()),
      fails(PhotoProblem.unreadable),
    );
  });

  test('the file window shows HEIC where its own list has none', () async {
    final window = FilePickerPlatform.instance = _Window();
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (system, type, shown) in [
      (TargetPlatform.windows, FileType.custom, ['jpg', 'png', 'heic']),
      (TargetPlatform.linux, FileType.custom, ['jpg', 'JPG', 'heic', 'HEIC']),
      (TargetPlatform.android, FileType.image, null),
      (TargetPlatform.iOS, FileType.image, null),
      (TargetPlatform.macOS, FileType.image, null),
    ]) {
      debugDefaultTargetPlatformOverride = system;
      expect(await pickPhotoFile('Photo'), isNull);
      expect(window.type, type, reason: '$system');
      expect(
        window.extensions,
        shown == null ? isNull : containsAll(shown),
        reason: '$system',
      );
    }
  });
}
