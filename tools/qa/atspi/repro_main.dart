// SPDX-License-Identifier: MPL-2.0
//
// UI-059: the smallest app that shows the two AT-SPI problems of the Flutter
// embedder for Linux (the text of the upstream report is in
// docs/qa/qa-009-a11y-l10n-audit.md):
//
// 1. Plain text gets the role «panel»: Orca says «panel» around the text.
// 2. A node that appears after the first frame («2 …», shown after five
//    seconds between «1 …» and «3 …») breaks the order of its parent's
//    children: new nodes go to the end, so AT-SPI and Orca read
//    1, 2, 4, 3, although Flutter's own semantics tree has 1, 2, 3, 4.
//
// `flutter create --platforms=linux repro`, put this file in
// repro/lib/main.dart, `flutter build linux`; tools/qa/atspi/run.sh does it.

import 'dart:async';

import 'package:flutter/material.dart';

void main() => runApp(const MaterialApp(home: Repro()));

class Repro extends StatefulWidget {
  const Repro({super.key});

  @override
  State<Repro> createState() => _ReproState();
}

class _ReproState extends State<Repro> {
  var _late = false;

  @override
  void initState() {
    super.initState();
    Timer(const Duration(seconds: 5), () => setState(() => _late = true));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('1 First text'),
          if (_late) const Text('2 Appears five seconds later'),
          const Text('3 Last text'),
          ElevatedButton(onPressed: () {}, child: const Text('4 Button')),
        ],
      ),
    ),
  );
}
