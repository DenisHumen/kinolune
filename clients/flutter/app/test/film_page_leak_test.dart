// SPDX-License-Identifier: MPL-2.0
//
// A film page leaves nothing behind (DSN-053): opened and closed again and
// again it keeps no picture, layer or notifier of the time before. With the
// bar on top and with the sidebar, whose strip draws the art of the page a
// second time (shell_bleed.dart).

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  for (final (name, ff, size, sidebar) in const [
    ('computer', FormFactor.desktop, Size(1440, 900), false),
    ('computer with the sidebar', FormFactor.desktop, Size(1440, 900), true),
    ('phone', FormFactor.phone, Size(390, 844), false),
    ('tv', FormFactor.tv, Size(960, 540), false),
  ]) {
    testWidgets('a film page opened four times keeps nothing, $name', (
      t,
    ) async {
      final live = <Object, String>{};
      void on(ObjectEvent e) => switch (e) {
        ObjectCreated() => live[e.object] = '${StackTrace.current}',
        ObjectDisposed() => live.remove(e.object),
        _ => null,
      };
      FlutterMemoryAllocations.instance.addListener(on);
      addTearDown(() => FlutterMemoryAllocations.instance.removeListener(on));
      resetImageCache();
      setSurface(t, size);
      final services = await demoServices(
        library: FakeLibrary.demo(
          scanStepDelay: Duration.zero,
          openFilms: true,
        ),
      );
      services.navSidebar.value = sidebar;
      await t.pumpWidget(
        testApp(services, formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      Future<void> pictures() async {
        for (var i = 0; i < 6; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)),
          );
          await settle(t, 3);
        }
      }

      Map<String, int> kinds() {
        final n = <String, int>{};
        for (final o in live.keys) {
          n.update('${o.runtimeType}', (v) => v + 1, ifAbsent: () => 1);
        }
        return n;
      }

      Future<Map<String, int>> visit() async {
        final poster = find.byWidgetPredicate(
          (w) => w is PosterCard && w.item.title == 'Tears of Steel',
        );
        await t.ensureVisible(poster.first);
        await settle(t, 6);
        await t.tap(poster.hitTestable().first);
        await settle(t, 20);
        await pictures();
        t.state<NavigatorState>(find.byType(Navigator).last).pop();
        await settle(t, 20);
        await pictures();
        return kinds();
      }

      // The first two fill the caches.
      await visit();
      final before = await visit();
      final known = live.keys.toSet();
      await visit();
      final after = await visit();
      final grown = [
        for (final MapEntry(key: k, value: n) in after.entries)
          if (n > (before[k] ?? 0)) k,
      ];
      final from = [
        for (final MapEntry(key: o, value: stack) in live.entries)
          if (!known.contains(o) && grown.contains('${o.runtimeType}'))
            '${o.runtimeType}\n${stack.split('\n').where((l) => l.contains('kinolune') || l.contains('pa_')).take(6).join('\n')}',
      ];
      expect(grown, isEmpty, reason: from.join('\n\n'));
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
