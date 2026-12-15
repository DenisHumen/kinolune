// SPDX-License-Identifier: MPL-2.0
//
// BUG-070: the network icon on Home when NetworkManager manages only an
// unused Wi-Fi adapter and the cable is run by another manager: no
// crossed Wi-Fi and no «Нет сети»; a pulled cable shows «Нет сети» again.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_network.dart';
import 'package:kinolune/network/network_controller.dart';
import 'package:kinolune/network/uplink_probe.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Finder _icon(IconData i) => find.byKey(ValueKey('network-icon-${i.codePoint}'));

void main() {
  setUpAll(loadAppFonts);

  Future<(NetworkController, void Function(Uplink?))> pump(
    WidgetTester tester,
    FakeNetworkBackend backend,
    Uplink? first,
  ) async {
    setSurface(tester, const Size(1440, 900));
    var link = first;
    final net = NetworkController(
      backend,
      poll: Duration.zero,
      panelPoll: Duration.zero,
      scanSettle: Duration.zero,
      uplink: () => link,
      uplinkPoll: Duration.zero,
    );
    await net.start();
    final services = await demoServices(network: net);
    services.locale.value = const Locale('ru');
    await tester.pumpWidget(testApp(services));
    await settle(tester);
    return (
      net,
      (Uplink? u) {
        link = u;
        net.checkUplink();
      },
    );
  }

  Future<void> done(WidgetTester tester, NetworkController net) async {
    await tester.pumpWidget(const SizedBox());
    net.dispose();
    await settle(tester, 4);
  }

  testWidgets('cable outside NetworkManager: wired icon, then no network', (
    tester,
  ) async {
    // NetworkManager: a Wi-Fi adapter, nothing joined, no managed cable.
    final backend = FakeNetworkBackend.demo(connected: false);
    final (net, setLink) = await pump(
      tester,
      backend,
      const Uplink('enp3s0', UplinkKind.ethernet),
    );
    expect(net.snapshot.online, isTrue);
    expect(_icon(Icons.wifi_off_rounded), findsNothing);
    expect(_icon(Icons.settings_ethernet_rounded), findsOneWidget);
    final tip = tester.widget<Tooltip>(
      find.ancestor(
        of: find.byKey(const ValueKey('network-icon')),
        matching: find.byType(Tooltip),
      ),
    );
    expect(tip.message, 'Проводная сеть');

    // The cable is pulled: «Нет сети» without NetworkManager saying so.
    setLink(null);
    await settle(tester);
    expect(_icon(Icons.wifi_off_rounded), findsOneWidget);

    // Back in.
    setLink(const Uplink('enp3s0', UplinkKind.ethernet));
    await settle(tester);
    expect(_icon(Icons.settings_ethernet_rounded), findsOneWidget);
    await done(tester, net);
  });

  testWidgets('Wi-Fi under iwd or a VPN: «Подключено через …»', (tester) async {
    final backend = FakeNetworkBackend.demo(connected: false);
    final (net, setLink) = await pump(
      tester,
      backend,
      const Uplink('wg0', UplinkKind.other),
    );
    expect(_icon(Icons.lan_rounded), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is Tooltip && w.message == 'Подключено через wg0',
      ),
      findsOneWidget,
    );
    setLink(const Uplink('wlan0', UplinkKind.wireless));
    await settle(tester);
    expect(_icon(Icons.wifi_rounded), findsOneWidget);
    await done(tester, net);
  });

  testWidgets('NetworkManager connected: its word stands, no probe', (
    tester,
  ) async {
    final backend = FakeNetworkBackend.demo();
    final (net, _) = await pump(
      tester,
      backend,
      const Uplink('enp3s0', UplinkKind.ethernet),
    );
    expect(net.snapshot.otherLink, isNull);
    expect(_icon(Icons.wifi_rounded), findsOneWidget);
    await done(tester, net);
  });
}
