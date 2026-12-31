// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: the link to Flutter's plugin itself, over its message channels.
// The app does not depend on `in_app_purchase`, so nothing registers the
// plugin for it.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:in_app_purchase_storekit/src/sk2_pigeon.g.dart'
    show InAppPurchase2API, InAppPurchase2CallbackAPI;
import 'package:pa_store_billing/src/store_kit.dart';

const _channel = 'dev.flutter.pigeon.in_app_purchase_storekit';

const _own = MethodChannel('app.kinolune/store_billing');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('the sheet of Apple, and where there is none', () async {
    const kit = PluginStoreKit();
    // A Mac has no native part.
    expect(await kit.manage('x'), isFalse);
    expect(await kit.willRenew('x'), isNull);
    final calls = <(String, Object?)>[];
    messenger.setMockMethodCallHandler(_own, (call) async {
      calls.add((call.method, call.arguments));
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_own, null));
    expect(await kit.manage('x'), isTrue);
    expect(await kit.willRenew('x'), isTrue);
    expect(calls, [('manage', 'x'), ('willRenew', 'x')]);
  });

  test('what the App Store tells is heard, by a second listener too', () async {
    var listening = 0;
    messenger.setMockDecodedMessageHandler(
      const BasicMessageChannel<Object?>(
        '$_channel.InAppPurchase2API.startListeningToTransactions',
        InAppPurchase2API.pigeonChannelCodec,
      ),
      (_) async {
        listening++;
        return <Object?>[null];
      },
    );
    messenger.setMockDecodedMessageHandler(
      const BasicMessageChannel<Object?>(
        '$_channel.InAppPurchase2API.stopListeningToTransactions',
        InAppPurchase2API.pigeonChannelCodec,
      ),
      (_) async => <Object?>[null],
    );
    var first = 0;
    var second = 0;
    final a = const PluginStoreKit().updates.listen((_) => first++);
    final b = const PluginStoreKit().updates.listen((_) => second++);
    await pumpEventQueue();
    expect(listening, 1);

    // A renewal, a refund, an approved Ask to Buy.
    await messenger.handlePlatformMessage(
      '$_channel.InAppPurchase2CallbackAPI.onTransactionsUpdated',
      InAppPurchase2CallbackAPI.pigeonChannelCodec.encodeMessage(<Object?>[
        <Object?>[],
      ]),
      (_) {},
    );
    await pumpEventQueue();
    expect((first, second), (1, 1));
    await a.cancel();
    await b.cancel();
  });
}
