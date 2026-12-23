// SPDX-License-Identifier: MPL-2.0
//
// BUG-210: what VoiceOver of a Mac is told about the text fields.

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/mac_field_names.dart';
import 'package:kinolune/widgets/named_field.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('a field has its name, value, error and place', (t) async {
    final semantics = t.ensureSemantics();
    final name = TextEditingController(text: 'NAS');
    addTearDown(name.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(
                key: const ValueKey('name'),
                controller: name,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const TextField(
                key: ValueKey('address'),
                decoration: InputDecoration(
                  labelText: 'Address',
                  errorText: 'Enter an address',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final ratio = t.view.devicePixelRatio;
    final root = RendererBinding
        .instance
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!;
    final fields = macTextFields(root, ratio);
    expect(fields, hasLength(2));
    expect(fields[0]['label'], 'Name');
    expect(fields[0]['value'], 'NAS');
    expect(fields[1]['label'], 'Address');
    expect('${fields[1]['help']}', contains('Enter an address'));
    for (final (i, key) in ['name', 'address'].indexed) {
      final place = t.getRect(find.byKey(ValueKey(key)));
      final middle = Offset(
        (fields[i]['x']! as double) + (fields[i]['width']! as double) / 2,
        (fields[i]['y']! as double) + (fields[i]['height']! as double) / 2,
      );
      expect(place.contains(middle), isTrue, reason: '$key $place $middle');
    }
    semantics.dispose();
  });

  testWidgets('a field with only a hint keeps its name when filled', (t) async {
    final semantics = t.ensureSemantics();
    final words = TextEditingController();
    addTearDown(words.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NamedField(
            name: 'Movies, shows',
            controller: words,
            child: TextField(
              controller: words,
              decoration: InputDecoration(
                hintText: 'Movies, shows',
                suffixIcon: IconButton(
                  tooltip: 'Clear',
                  onPressed: words.clear,
                  icon: const Icon(Icons.close),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Map<String, Object> field() => macTextFields(
      RendererBinding
          .instance
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
      t.view.devicePixelRatio,
    ).single;
    expect(field()['label'], 'Movies, shows');
    await t.enterText(find.byType(TextField), 'bunny');
    await t.pumpAndSettle();
    expect(field()['label'], 'Movies, shows');
    expect(field()['value'], 'bunny');
    // The button in the field stays a button of its own.
    expect(
      t.getSemantics(find.byType(IconButton)),
      isSemantics(tooltip: 'Clear', isButton: true, isTextField: false),
    );
    semantics.dispose();
  });
}
