// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../widgets/settings_tiles.dart';
import 'provider_proxy.dart';

/// «Метаданные через Kinolune+» (SUB-014): the switch and one sentence on
/// how it does now. Nothing for who has no Kinolune+, and nothing to turn on
/// while our service does not give it.
class ProviderProxyTile extends StatefulWidget {
  const ProviderProxyTile({super.key, this.controller});

  /// Defaults to the app's [providerProxy].
  final ProviderProxyController? controller;

  @override
  State<ProviderProxyTile> createState() => _ProviderProxyTileState();
}

class _ProviderProxyTileState extends State<ProviderProxyTile> {
  Timer? _look;
  ProviderProxyStatus? _shown;

  ProviderProxyController? get _controller =>
      widget.controller ?? providerProxy;

  @override
  void initState() {
    super.initState();
    // The core learns of trouble from its own requests and tells nobody.
    if (_controller case final c?) {
      _look = Timer.periodic(const Duration(seconds: 5), (_) {
        if (mounted && c.enabled && c.status != _shown) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _look?.cancel();
    super.dispose();
  }

  String _time(ProviderProxyStatus s) =>
      TimeOfDay.fromDateTime(s.until ?? DateTime.now()).format(context);

  String _sentence(BuildContext context, ProviderProxyController c) {
    final l = context.l10n;
    if (!c.enabled) return l.settingsProviderProxyOff;
    if (c.withdrawn) return l.settingsProviderProxyNone;
    final s = _shown = c.status;
    return switch (s.trouble) {
      null => l.settingsProviderProxyOn,
      ProviderProxyTrouble.quota => l.settingsProviderProxyQuota(_time(s)),
      ProviderProxyTrouble.downloads => l.settingsProviderProxyDownloads(
        _time(s),
      ),
      ProviderProxyTrouble.down => l.settingsProviderProxyDown,
      ProviderProxyTrouble.partly => l.settingsProviderProxyPartly,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (c == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => c.offered || c.withdrawn
          ? SettingsSwitchTile(
              key: const ValueKey('settings-provider-proxy'),
              icon: Icons.cloud_sync_outlined,
              title: context.l10n.settingsProviderProxyTitle,
              subtitle: _sentence(context, c),
              value: c.enabled,
              onChanged: (on) => unawaited(c.setEnabled(on)),
            )
          : const SizedBox.shrink(),
    );
  }
}
