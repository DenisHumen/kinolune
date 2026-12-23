// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/system/hdr_window.dart';
import 'package:pa_player/src/video/texture_size.dart';

void main() {
  const uhd = Size(3840, 2160);

  test('a 4K film gets the pixels it covers on the screen', () {
    expect(
      textureSizeFor(uhd, const Size(1920, 1080), BoxFit.contain),
      const Size(1920, 1080),
    );
    expect(
      textureSizeFor(uhd, const Size(3440, 1440), BoxFit.contain),
      const Size(2560, 1440),
    );
    expect(
      textureSizeFor(const Size(3840, 1600), uhd / 2, BoxFit.contain),
      const Size(1920, 800),
    );
  });

  test('a cropped picture keeps the pixels of the part that is seen', () {
    expect(
      textureSizeFor(uhd, const Size(1720, 720), BoxFit.cover),
      const Size(1720, 968),
    );
    // The forced aspect ratios stretch the texture.
    expect(
      textureSizeFor(uhd, const Size(1440, 1080), BoxFit.fill),
      const Size(1440, 1080),
    );
  });

  test('the texture is never larger than the film', () {
    const sd = Size(720, 576);
    for (final fit in [BoxFit.contain, BoxFit.cover, BoxFit.fill]) {
      expect(textureSizeFor(sd, uhd, fit), sd);
    }
    // Stretched to one side only.
    expect(
      textureSizeFor(sd, const Size(1000, 288), BoxFit.fill),
      const Size(720, 288),
    );
    expect(textureSizeFor(uhd, Size.zero, BoxFit.contain), uhd);
  });

  testWidgets('a resized window changes the texture once', (tester) async {
    var changes = 0;
    final sizer = TextureSizer()..onChanged = () => changes++;
    addTearDown(sizer.dispose);
    expect(sizer.of(uhd), uhd);

    sizer.box = const Size(1920, 1080);
    await tester.pump(Duration.zero);
    expect(changes, 1, reason: 'the first place is taken at once');

    for (var w = 1000.0; w < 1280; w += 40) {
      sizer.box = Size(w, w * 9 / 16);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(changes, 1);
    await tester.pump(TextureSizer.settle);
    expect(changes, 2);

    sizer.fit = BoxFit.cover;
    await tester.pump(TextureSizer.settle);
    expect(changes, 3);
  });

  testWidgets('the place is told without a hole in the page', (tester) async {
    final places = <Rect>[];
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Center(
        child: SizedBox(
          width: 100,
          height: 50,
          child: VideoHole.placeOnly(onPlaced: places.add),
        ),
      ),
    );
    expect(places.single.size, const Size(200, 100));
    expect(find.byType(VideoHole), paintsNothing);
  });
}
