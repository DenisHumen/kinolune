// SPDX-License-Identifier: MPL-2.0
//
// BUG-211: VoiceOver and «Reduce motion» of macOS come from the runner, live,
// and reach MediaQuery.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/mac_accessibility.dart';
import 'package:kinolune/platform/reduce_motion.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const channel = MethodChannel('test/accessibility');

  testWidgets('the flags of the runner, then its changes', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'voiceOver': true, 'reduceMotion': false},
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final flags = MacAccessibility(channel: channel);
    addTearDown(flags.dispose);
    await flags.start();
    expect(flags.value, (voiceOver: true, reduceMotion: false));

    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('changed', {'voiceOver': false, 'reduceMotion': true}),
      ),
      (_) {},
    );
    expect(flags.value, (voiceOver: false, reduceMotion: true));
  });

  testWidgets('without the channel both are off', (t) async {
    final flags = MacAccessibility(channel: channel);
    addTearDown(flags.dispose);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) => throw MissingPluginException(),
    );
    await flags.start();
    expect(flags.value, MacAccessibility.none);
  });

  testWidgets('MediaQuery of every screen follows them', (t) async {
    addTearDown(() => MacAccessibility.instance.value = MacAccessibility.none);
    late MediaQueryData seen;
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: SystemReduceMotion(
          child: Builder(
            builder: (context) {
              seen = MediaQuery.of(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    expect(seen.accessibleNavigation || seen.disableAnimations, isFalse);
    MacAccessibility.instance.value = (voiceOver: true, reduceMotion: true);
    await t.pump();
    expect(seen.accessibleNavigation, isTrue);
    expect(seen.disableAnimations, isTrue);
  });
}
