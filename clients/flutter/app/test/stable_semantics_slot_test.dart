// SPDX-License-Identifier: MPL-2.0
//
// UI-059: the Linux embedder adds a semantics node that appears later to the
// end of its parent's children, so Orca reads a late card after the rest of
// the page. [StableSemanticsSlot] keeps one node in place from the first
// frame; the card arrives as its children.

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/stable_semantics_slot.dart';
import 'package:material_ui/material_ui.dart';

class _Page extends StatefulWidget {
  const _Page();

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  String? card;

  void show(String? value) => setState(() => card = value);

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    // A page's own node (a scroll view in the app).
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Title'),
        StableSemanticsSlot(
          phase: card,
          child: card == null
              ? const SizedBox.shrink()
              : Column(
                  children: [
                    Text('$card heading'),
                    Text('$card body'),
                  ],
                ),
        ),
        const Text('Language'),
      ],
      ),
    ),
  );
}

List<SemanticsNode> _children(SemanticsNode n) =>
    n.debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder);

SemanticsNode _root(WidgetTester t) =>
    t.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;

/// The node that holds the page's three parts.
SemanticsNode _page(WidgetTester t) {
  var n = _root(t);
  while (_children(n).length == 1) {
    n = _children(n).single;
  }
  return n;
}

void main() {
  testWidgets('an empty slot keeps its node between its siblings and takes '
      'no space', (t) async {
    final semantics = t.ensureSemantics();
    await t.pumpWidget(const _Page());
    final slot = t.renderObject<RenderStableSlot>(
      find.byType(StableSemanticsSlot),
    );
    expect(slot.size, Size.zero);
    final page = _children(_page(t));
    expect(page.map((n) => n.label), ['Title', '', 'Language']);
    expect(page[1].id, slot.debugSemantics!.id);
    semantics.dispose();
  });

  testWidgets('a card that shows up later arrives inside the kept node, in '
      'order', (t) async {
    final semantics = t.ensureSemantics();
    await t.pumpWidget(const _Page());
    final before = _children(_page(t)).map((n) => n.id).toList();

    t.state<_PageState>(find.byType(_Page)).show('QR');
    await t.pump();
    final page = _children(_page(t));
    // The page's own nodes are the same ones: nothing new is added to the
    // page, so nothing can land at its end.
    expect(page.map((n) => n.id), before);
    expect(_children(page[1]).map((n) => n.label), ['QR heading', 'QR body']);

    // Another card is built anew: all its nodes are new, added in order.
    final old = _children(page[1]).map((n) => n.id).toSet();
    t.state<_PageState>(find.byType(_Page)).show('Done');
    await t.pump();
    final card = _children(_children(_page(t))[1]);
    expect(card.map((n) => n.label), ['Done heading', 'Done body']);
    expect(card.map((n) => n.id).toSet().intersection(old), isEmpty);
    expect(_children(_page(t)).map((n) => n.id), before);

    // Hidden again: the node stays.
    t.state<_PageState>(find.byType(_Page)).show(null);
    await t.pump();
    expect(_children(_page(t)).map((n) => n.id), before);
    semantics.dispose();
  });
}
