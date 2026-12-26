// SPDX-License-Identifier: MPL-2.0
//
// DSN-060: the picture that is missing carries the flat mark of the brand
// (design/brand/v3/mark.svg), not the first logo and not a film icon.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/logo.dart';
import 'package:material_ui/material_ui.dart';

const _side = 256;

Future<Uint8List> _alpha(void Function(Canvas canvas) paint) async {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  final image = await recorder.endRecording().toImage(_side, _side);
  final data = await image.toByteData();
  return Uint8List.fromList([
    for (var i = 3; i < data!.lengthInBytes; i += 4) data.getUint8(i),
  ]);
}

void main() {
  testWidgets('the drawn mark is the mark of the brand', (t) async {
    await t.pumpWidget(
      const Center(
        child: FlatMark(size: _side + .0, color: Color(0xffffffff)),
      ),
    );
    final painter = t
        .widget<CustomPaint>(
          find.descendant(
            of: find.byType(FlatMark),
            matching: find.byType(CustomPaint),
          ),
        )
        .painter!;
    await t.runAsync(() async {
      final svg = await File('../../../design/brand/v3/mark.svg')
          .readAsString();
      final master = await vg.loadPicture(SvgStringLoader(svg), null);
      final expected = await _alpha((c) {
        c.scale(_side / master.size.width);
        c.drawPicture(master.picture);
      });
      final drawn = await _alpha(
        (c) => painter.paint(c, const Size.square(_side + .0)),
      );
      expect(expected.where((a) => a > 128).length, greaterThan(8000));
      // The library draws the long arcs of the file by curves a third of a
      // pixel off the circle; the painter has the circles themselves. No
      // pixel is on one side in one and on the other in the other.
      final apart = [
        for (var i = 0; i < drawn.length; i++)
          if ((drawn[i] - expected[i]).abs() > 128) (i % _side, i ~/ _side),
      ];
      expect(apart, isEmpty);
      final ink = expected.fold(0, (sum, a) => sum + a);
      expect(drawn.fold(0, (sum, a) => sum + a) / ink, closeTo(1, .005));
    });
  });

  for (final (style, size, mark, note) in [
    (ArtStyle.poster, const Size(120, 180), true, false),
    (ArtStyle.backdrop, const Size(320, 180), true, false),
    (ArtStyle.album, const Size(160, 160), false, true),
    // A hero has words over it: it stays empty.
    (ArtStyle.backdrop, const Size(1280, 432), false, false),
  ]) {
    testWidgets('$style of $size', (t) async {
      await t.binding.setSurfaceSize(const Size(1400, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          theme: buildKinoluneTheme(FormFactor.phone),
          home: Center(
            child: SizedBox.fromSize(
              size: size,
              child: BrandPlaceholder(style: style, title: 'Heat'),
            ),
          ),
        ),
      );
      expect(find.byType(FlatMark), mark ? findsOneWidget : findsNothing);
      expect(
        find.byIcon(Icons.music_note_rounded),
        note ? findsOneWidget : findsNothing,
      );
      expect(find.byIcon(Icons.movie_outlined), findsNothing);
      if (style == ArtStyle.poster) {
        // The title keeps its place: the mark ends above it.
        expect(
          t.getRect(find.byType(FlatMark)).bottom,
          lessThan(t.getRect(find.text('Heat')).top),
        );
      }
    });
  }
}
