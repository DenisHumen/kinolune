// SPDX-License-Identifier: MPL-2.0
//
// SUB-042: any picture of the person as the photo of the account: the square
// in its middle, small and opaque. The app makes it itself, so a photo of
// many megabytes goes, and nothing but the pixels leaves the device (no place
// and no camera). The system's own decoders read the file: HEIC opens where
// the system can.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugPrint, defaultTargetPlatform;

/// Why a file cannot be the photo.
enum PhotoProblem {
  /// More bytes or pixels than the app opens.
  tooLarge,

  /// Not a picture, damaged, or of a kind this system does not read.
  unreadable,
}

class PhotoException implements Exception {
  const PhotoException(this.problem);

  final PhotoProblem problem;

  @override
  String toString() => 'PhotoException(${problem.name})';
}

/// Side of the photo, px.
const kPhotoSide = 384;

/// The largest file the app opens for a photo, bytes.
const kPhotoFileLimit = 30 * 1000 * 1000;

/// The most pixels it decodes.
const kPhotoPixelLimit = 100 * 1000 * 1000;

/// The largest photo it sends, bytes.
const kPhotoSendLimit = 1000 * 1000;

/// What the file window of Windows and Linux shows. Its own list of pictures
/// has no HEIC: the photos of an iPhone would be missing without a word. So
/// they are shown, and one that does not open is answered with the reason.
const _pictures = [
  'jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif', 'heic', 'heif', //
];

/// Lets the person choose a picture; null: changed their mind. Throws
/// [PhotoException].
Future<Uint8List?> pickPhotoFile(String title) async {
  final allowed = switch (defaultTargetPlatform) {
    TargetPlatform.windows => _pictures,
    // The window of Linux tells IMG_1.HEIC from img_1.heic.
    TargetPlatform.linux => [
      ..._pictures,
      for (final e in _pictures) e.toUpperCase(),
    ],
    _ => null,
  };
  final file = await FilePicker.pickFile(
    dialogTitle: title,
    type: allowed == null ? FileType.image : FileType.custom,
    allowedExtensions: allowed,
  );
  if (file == null) return null;
  try {
    return await readPhoto(file.readAsByteStream());
  } finally {
    // The picker of a phone hands over a copy in the app's cache.
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        if (file.path case final path?) await File(path).delete();
      } on FileSystemException catch (e) {
        debugPrint('Copy of the chosen photo not deleted: ${e.osError}');
      }
    }
  }
}

/// All of [file], no more than [limit] bytes.
Future<Uint8List> readPhoto(
  Stream<List<int>> file, {
  int limit = kPhotoFileLimit,
}) async {
  final out = BytesBuilder(copy: false);
  try {
    await for (final part in file) {
      if (out.length + part.length > limit) {
        throw const PhotoException(PhotoProblem.tooLarge);
      }
      out.add(part);
    }
  } on IOException catch (e) {
    debugPrint('Chosen photo not read: ${e.runtimeType}');
    throw const PhotoException(PhotoProblem.unreadable);
  }
  return out.takeBytes();
}

/// The middle square of the picture [file] as an opaque PNG of
/// [kPhotoSide]; what is transparent becomes white. Throws [PhotoException].
Future<Uint8List> squarePhoto(
  Uint8List file, {
  int pixelLimit = kPhotoPixelLimit,
}) async {
  ui.Image? picture;
  try {
    picture = await _decode(file, pixelLimit);
    final png = await _draw(picture);
    if (png.length > kPhotoSendLimit) {
      throw const PhotoException(PhotoProblem.tooLarge);
    }
    return png;
  } on PhotoException {
    rethrow;
  } catch (e) {
    // The engine throws plain exceptions of its own for a file it cannot
    // read.
    debugPrint('Chosen photo not opened: ${e.runtimeType}');
    throw const PhotoException(PhotoProblem.unreadable);
  } finally {
    picture?.dispose();
  }
}

Future<ui.Image> _decode(Uint8List file, int pixelLimit) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(file);
  ui.ImageDescriptor? source;
  try {
    source = await ui.ImageDescriptor.encoded(buffer);
    final (w, h) = (source.width, source.height);
    if (w < 1 || h < 1) throw const PhotoException(PhotoProblem.unreadable);
    if (w * h > pixelLimit) throw const PhotoException(PhotoProblem.tooLarge);
    if (math.min(w, h) <= kPhotoSide) return await _frame(source);
    // One side only, the other follows: the picture keeps its shape.
    final lying = w > h;
    final image = await _frame(
      source,
      width: lying ? null : kPhotoSide,
      height: lying ? kPhotoSide : null,
    );
    // A photo its EXIF turns may have been measured before the turn: then
    // the other side is the short one.
    if (image.width == image.height || (image.width > image.height) == lying) {
      return image;
    }
    image.dispose();
    return await _frame(
      source,
      width: lying ? kPhotoSide : null,
      height: lying ? null : kPhotoSide,
    );
  } finally {
    source?.dispose();
    buffer.dispose();
  }
}

/// The first frame, decoded to [width] or [height].
Future<ui.Image> _frame(
  ui.ImageDescriptor source, {
  int? width,
  int? height,
}) async {
  final codec = await source.instantiateCodec(
    targetWidth: width,
    targetHeight: height,
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

Future<Uint8List> _draw(ui.Image picture) async {
  final (w, h) = (picture.width.toDouble(), picture.height.toDouble());
  final side = math.min(w, h);
  final square = ui.Offset.zero & ui.Size.square(kPhotoSide.toDouble());
  final recorder = ui.PictureRecorder();
  const white = ui.Color(0xFFFFFFFF); // color-ignore: part of the picture
  ui.Canvas(recorder)
    ..drawRect(square, ui.Paint()..color = white)
    ..drawImageRect(
      picture,
      ui.Rect.fromLTWH((w - side) / 2, (h - side) / 2, side, side),
      square,
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
  final drawn = recorder.endRecording();
  try {
    final image = await drawn.toImage(kPhotoSide, kPhotoSide);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw const PhotoException(PhotoProblem.unreadable);
      return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    drawn.dispose();
  }
}
