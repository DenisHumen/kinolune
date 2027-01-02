// SPDX-License-Identifier: MPL-2.0
// DSN-083: a page pulled down past its top has no empty strip over its hero.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/hero_art.dart' show HeroFadeOut;

void main() {
  const art = ValueKey('art');

  Future<void> page(WidgetTester t, ScrollPhysics physics) => t.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: CustomScrollView(
        physics: physics,
        slivers: const [
          SliverToBoxAdapter(
            child: SizedBox(
              height: 300,
              child: HeroFadeOut(from: .5, child: SizedBox.expand(key: art)),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: 2000)),
        ],
      ),
    ),
  );

  testWidgets('the picture grows up to the edge and comes back', (t) async {
    await page(t, const BouncingScrollPhysics());
    Rect at() => t.getRect(find.byKey(art));
    expect(at(), const Rect.fromLTWH(0, 0, 800, 300));
    final finger = await t.startGesture(const Offset(400, 100));
    await finger.moveBy(const Offset(0, 40));
    await finger.moveBy(const Offset(0, 160));
    await t.pump();
    final pulled = at();
    expect(pulled.top, moreOrLessEquals(0, epsilon: .01));
    expect(pulled.bottom, greaterThan(340), reason: 'the page went down');
    expect(pulled.center.dx, moreOrLessEquals(400, epsilon: .01));
    expect(
      pulled.width / pulled.height,
      moreOrLessEquals(800 / 300, epsilon: .01),
      reason: 'the picture keeps its shape',
    );
    await finger.up();
    await t.pumpAndSettle();
    expect(at(), const Rect.fromLTWH(0, 0, 800, 300));
  });

  testWidgets('scrolled away, it does not change', (t) async {
    await page(t, const BouncingScrollPhysics());
    await t.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await t.pumpAndSettle();
    expect(t.getSize(find.byKey(art)), const Size(800, 300));
    final r = t.getRect(find.byKey(art));
    expect(r.height, 300);
    expect(r.top, lessThan(0));
  });

  testWidgets('pages that stop at their ends stay as they are', (t) async {
    await page(t, const ClampingScrollPhysics());
    await t.drag(find.byType(CustomScrollView), const Offset(0, 200));
    await t.pump();
    expect(t.getRect(find.byKey(art)), const Rect.fromLTWH(0, 0, 800, 300));
  });
}
