// SPDX-License-Identifier: MPL-2.0
//
// BUG-448: what the walk through the settings of an iPhone found.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/app_localizations.dart';
import 'package:kinolune/platform/folder_access.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/format.dart';
import 'package:kinolune/widgets/settings_page.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _group = '00000000-0000-0000-0000-000000000000';
const _files =
    '/private/var/mobile/Containers/Shared/AppGroup/$_group/'
    'File Provider Storage';

void main() {
  final l = lookupAppLocalizations(const Locale('ru'));

  test('a folder of «Files» has the name it has there', () {
    expect(displayFilePath(l, '$_files/Films'), 'Films');
    expect(displayFilePath(l, '$_files/Films/1922'), 'Films / 1922');
    expect(displayFilePath(l, _files), l.devicesThisDeviceTag);
  });

  test('a fast disk has no tenths', () {
    expect(formatSpeed(l, 2099 * 1000 * 1000), isNot(contains(',')));
    expect(formatSpeed(l, 12300 * 1000), contains('12,3'));
  });

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildKinoluneTheme(FormFactor.phone),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: child,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the way back stays on a long page', (tester) async {
    await pump(
      tester,
      SettingsPage(
        title: 'Страница',
        children: [
          for (var i = 0; i < 40; i++)
            SettingsTile(icon: Icons.folder_outlined, title: 'Строка $i'),
        ],
      ),
    );
    expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
    await tester.drag(find.text('Строка 5'), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Строка 1').hitTestable(), findsNothing);
    expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
  });

  testWidgets('a folder is chosen, not typed, on an iPhone', (tester) async {
    final before = FolderAccess.instance;
    addTearDown(() => FolderAccess.instance = before);
    const channel = MethodChannel('test/folders');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'pick' ? '$_files/Films' : null,
    );
    FolderAccess.instance = FolderAccess(channel: channel, onIos: true);
    tester.view
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final services = await demoServices();
    await tester.pumpWidget(testApp(services, section: Section.settings));
    await settle(tester);
    showAddSourceDialog(tester.element(find.byType(Scaffold).first));
    await settle(tester, 6);
    await tester.tap(find.byKey(const ValueKey('source-place-local')));
    await settle(tester, 6);
    expect(find.byKey(const ValueKey('source-folder')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('source-folder-pick')));
    await settle(tester, 6);
    expect(find.text('Films'), findsOneWidget);
    expect(find.textContaining('private/var'), findsNothing);
  });

  testWidgets('a small picture in a row has no title on it', (tester) async {
    for (final (width, shown) in [(41.0, false), (120.0, true)]) {
      await pump(
        tester,
        Center(
          child: SizedBox(
            width: width,
            height: width * 1.5,
            child: const BrandPlaceholder(
              style: ArtStyle.poster,
              title: 'Nosferatu',
            ),
          ),
        ),
      );
      expect(
        find.text('Nosferatu'),
        shown ? findsOneWidget : findsNothing,
        reason: '$width',
      );
    }
  });
}
