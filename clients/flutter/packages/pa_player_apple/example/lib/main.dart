// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: runner of pa_player_apple on iPhone, iPad and Mac. Opens the
// sample (assets/media/sample.mkv from tool/make_sample.sh) or any path or
// URL; the OSD below is deliberately minimal — the real one comes with UI-013.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player_apple/pa_player_apple.dart';

import 'osd.dart';

void main() {
  runApp(const ExampleApp());
  PaPlayerApple.prewarmOsd();
}

/// The OSD engine runs this entrypoint above the video.
@pragma('vm:entry-point')
void osdMain() => runOsd();

/// Copies the bundled sample to a file mpv can open; `null` without it.
Future<String?> sampleFile() async {
  final ByteData data;
  try {
    data = await rootBundle.load('assets/media/sample.mkv');
  } on FlutterError {
    return null;
  }
  final file = File('${Directory.systemTemp.path}/pa_player_apple_sample.mkv');
  await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
  return file.path;
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Kinolune Player', // l10n-ignore
    theme: ThemeData(colorSchemeSeed: Colors.indigo, brightness: Brightness.dark),
    home: const ExampleHome(),
  );
}

class ExampleHome extends StatefulWidget {
  const ExampleHome({super.key});

  @override
  State<ExampleHome> createState() => _ExampleHomeState();
}

class _ExampleHomeState extends State<ExampleHome> {
  final _uri = TextEditingController();
  String _status = '';
  int _resumeMs = 0;

  Future<void> _open(String? uri) async {
    if (uri == null || uri.isEmpty) {
      setState(() => _status = 'No sample: run tool/make_sample.sh'); // l10n-ignore
      return;
    }
    final state = await PaPlayerApple.open([
      PlayerItem(uri, title: uri.split('/').last, subtitle: 'pa_player_apple'),
    ], startPositionMs: _resumeMs);
    if (!mounted) return;
    final position = (state?['position_ms'] as num?)?.toInt() ?? 0;
    setState(() {
      _resumeMs = state?['completed'] == true ? 0 : position;
      _status = 'Closed at ${position ~/ 1000} s'; // l10n-ignore
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('pa_player_apple')), // l10n-ignore
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        FilledButton.icon(
          onPressed: () async => _open(await sampleFile()),
          icon: const Icon(Icons.play_arrow),
          label: const Text('Play the sample'), // l10n-ignore
        ),
        const SizedBox(height: 24),
        TextField(
          controller: _uri,
          decoration: const InputDecoration(labelText: 'Path or URL'), // l10n-ignore
        ),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: () => _open(_uri.text.trim()), child: const Text('Play')), // l10n-ignore
        const SizedBox(height: 24),
        Text(_status),
      ],
    ),
  );
}
