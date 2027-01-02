// SPDX-License-Identifier: MPL-2.0
//
// BUG-818: a folder out of a long list with a remote. «Right» leads to the
// action from any row, «Left» back to it; «Back» out of a folder is on that
// folder.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:kinolune/widgets/thing_row.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

class _Folders extends StatefulWidget {
  const _Folders({required this.onChoose});

  final ValueChanged<String> onChoose;

  @override
  State<_Folders> createState() => _FoldersState();
}

class _FoldersState extends State<_Folders> {
  String _dir = '';
  bool _reading = false;

  Future<void> _open(String dir) async {
    setState(() {
      _dir = dir;
      _reading = true;
    });
    // A server answers after a while.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (mounted) setState(() => _reading = false);
  }

  @override
  Widget build(BuildContext context) => FormWindow(
    place: _dir,
    padded: false,
    title: 'Folders $_dir',
    onBack: _dir.isEmpty ? null : () => unawaited(_open('')),
    onUp: _dir.isEmpty ? null : () => unawaited(_open('')),
    main: FormAction(
      key: const ValueKey('choose'),
      icon: Icons.check_rounded,
      label: 'Choose',
      onPressed: () => widget.onChoose(_dir),
    ),
    children: [
      if (!_reading)
        for (var i = 0; i < (_dir.isEmpty ? 200 : 3); i++)
          ThingRow(
            key: ValueKey('row-$_dir-$i'),
            picture: const ThingPicture(icon: Icons.folder_outlined, size: 40),
            title: 'Folder $_dir $i',
            onTap: () => unawaited(_open('$i')),
          ),
    ],
  );
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a long list of folders with a remote', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    String? chosen;
    unawaited(
      showKForm<void>(
        context: t.element(find.byType(AppShell)),
        builder: (_) => _Folders(onChoose: (d) => chosen = d),
      ),
    );
    await settle(t, 10);
    String? on() {
      String? key;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
        final k = e.widget.key;
        if (k is ValueKey<String> &&
            (k.value.startsWith('row-') || k.value == 'choose')) {
          key = k.value;
        }
        return key == null;
      });
      return key;
    }

    Future<void> press(LogicalKeyboardKey key, [int frames = 3]) async {
      await t.sendKeyEvent(key);
      await settle(t, frames);
    }

    expect(on(), 'row--0');
    for (var i = 0; i < 12; i++) {
      await press(LogicalKeyboardKey.arrowDown);
    }
    expect(on(), 'row--12');
    await press(LogicalKeyboardKey.arrowRight);
    expect(on(), 'choose', reason: 'not 187 rows away');
    await press(LogicalKeyboardKey.arrowLeft);
    expect(on(), 'row--12');

    await press(LogicalKeyboardKey.select, 10);
    expect(on(), 'row-12-0', reason: 'inside, the first one');
    await press(LogicalKeyboardKey.escape, 10);
    expect(on(), 'row--12', reason: 'the folder it came out of');

    await press(LogicalKeyboardKey.select, 10);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.select);
    expect(chosen, '12');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
