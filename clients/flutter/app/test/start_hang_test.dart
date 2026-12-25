// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the real way from `main()` to `runApp` over a real library on the
// Rust core, while nothing else answers: no platform channel, no network.
// Whatever waits for one of them before the first screen, however deep,
// fails here. Which waits are there at all: test/start_order_test.dart.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/start/start_screen.dart';
import 'package:kinolune/start/start_trace.dart';

import 'support/native_library.dart';

class _HungNetwork extends HttpOverrides {
  int asked = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (url, proxyHost, proxyPort) {
          asked++;
          return Completer<ConnectionTask<Socket>>().future;
        };
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('the first screen comes though nothing else answers', () async {
    await RustLibrary.ensureInitialized(
      externalLibrary: openBuiltCoreLibrary(),
    );
    final dir = Directory.systemTemp.createTempSync('kinolune_start_');
    // As on Windows and a Mac, on every host.
    SystemTransparency.debugPlatformHasFlag = true;
    final channels = <String>{};
    binding.defaultBinaryMessenger.allMessagesHandler = (channel, _, _) {
      // The folders are asked of the system itself, which answers.
      if (channel == 'plugins.flutter.io/path_provider') {
        return Future.value(
          const StandardMethodCodec().encodeSuccessEnvelope(dir.path),
        );
      }
      channels.add(channel);
      return Completer<Never>().future;
    };
    final http = HttpOverrides.current;
    final network = _HungNetwork();
    HttpOverrides.global = network;
    addTearDown(() {
      StartScreen.dismiss();
      HttpOverrides.global = http;
      binding.defaultBinaryMessenger.allMessagesHandler = null;
      SystemTransparency.debugPlatformHasFlag = null;
    });

    // Opening a new library is the slow part, on a busy computer above all.
    final (services, _, start, _) = await app
        .startUp(const [], system: false)
        .timeout(
          const Duration(seconds: 20),
          onTimeout: () => fail(
            'something before the first screen waits; asked: $channels, '
            'last step: ${StartTrace.instance.steps.last.name}',
          ),
        );

    expect(services.loaded, isTrue);
    expect(services.joined, isFalse);
    expect(services.library, isA<RustLibrary>());
    expect(start!.onRustCore, isTrue);
    expect(network.asked, 0, reason: 'the network was asked');
    // The keychain may put a question in front of the user.
    expect(channels.where((c) => c.contains('secure_storage')), isEmpty);
    expect(channels.where((c) => c.contains('secrets')), isEmpty);
    await services.library.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows: the logs of the core are still open.
    }
  });
}
