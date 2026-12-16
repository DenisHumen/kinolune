// SPDX-License-Identifier: MPL-2.0
//
// «О канале» panels over the core (TWI-037, full builds): GQL
// `ChannelPanels` when the signed remote config allows it
// (`pa_twitch::panels`); null otherwise, and the channel page shows the
// Helix description instead. Every link is checked again by
// [ChannelLink.parse] before the app can open it.

import 'package:pa_core/pa_core.dart' as core;

import '../screens/twitch/channel/channel_links.dart';

/// The app's [ChannelPanelsLoader] over [config].
ChannelPanelsLoader coreChannelPanelsLoader(core.CoreRemoteConfig config) =>
    (channelId) async {
      final got = await core.twitchChannelPanels(
        config: config,
        channelId: channelId,
      );
      return got == null ? null : channelPanelsFromCore(got);
    };

/// [ChannelPanelsData] from the core's answer.
ChannelPanelsData channelPanelsFromCore(core.CoreTwitchChannelPanels data) =>
    ChannelPanelsData(
      panels: [for (final p in data.panels) _panel(p)],
      extensionsHidden: data.extensionsHidden,
      bannerUrl: data.bannerUrl,
    );

ChannelPanel _panel(core.CoreTwitchPanel p) => ChannelPanel(
  id: p.id,
  title: p.title,
  imageUrl: p.imageUrl,
  link: p.linkUrl == null ? null : ChannelLink.parse(p.linkUrl!),
  body: [for (final b in p.body) _block(b)],
);

PanelBlock _block(core.CoreTwitchPanelBlock b) => b.items.isNotEmpty
    ? PanelBlock.list([for (final i in b.items) _runs(i)], ordered: b.ordered)
    : PanelBlock.paragraph(_runs(b.paragraph));

List<PanelRun> _runs(List<core.CoreTwitchPanelRun> runs) => [
  for (final r in runs) _run(r),
];

PanelRun _run(core.CoreTwitchPanelRun r) {
  if (r.isBreak) return const PanelRun.lineBreak();
  final link = r.linkUrl == null ? null : ChannelLink.parse(r.linkUrl!);
  // A link the app would not open stays as plain text.
  return link == null
      ? PanelRun.text(r.text, bold: r.bold)
      : PanelRun.link(r.text, link, bold: r.bold);
}
