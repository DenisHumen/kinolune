// SPDX-License-Identifier: MPL-2.0
//
// «Ссылки канала» (TWI-037): the panels a streamer puts under the stream
// (banner, heading, text, link) and the links of the channel description.
//
// Where they come from:
// - full builds with the signed-config flag `twitch.panels_gql` and the
//   `ChannelPanels` hash: GQL panels from the core (`pa_twitch::panels`),
//   through [channelPanelsLoader];
// - store builds, the flag off, or no answer: the Helix description with
//   its links clickable, and «Все панели — на Twitch».
// Store builds never call the loader ([loadChannelPanels] checks the
// compile-time flavor first), so no GQL request leaves them whatever the
// config says.
//
// Links: only http and https with a real host and no user info
// ([ChannelLink.parse], the same rule as the core's `SafeLink`); each link
// button says where it goes, «откроется в браузере · example.com». A tap
// opens the system browser (`url_launcher`); a TV has none and shows a QR
// code for the phone instead. Extension panels are not shown, only
// «Расширения — на Twitch».

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../../flavor.dart';
import '../../../l10n/l10n.dart';
import '../../../services/external_links.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../widgets/artwork_image.dart';
import '../../../widgets/focusable.dart';
import '../../../widgets/qr_code.dart';
import '../../../widgets/settings_tiles.dart' show copyLink;
import '../twitch_widgets.dart' show showOpenOnTwitch;
import '../../../widgets/k_overlays.dart';

/// A link the app may open: http(s), a host with a dot, no user info.
@immutable
class ChannelLink {
  const ChannelLink._(this.url, this.domain);

  /// Most characters of a URL we accept.
  static const maxLength = 2048;

  final Uri url;

  /// The host the browser opens, lower case, without `www.`.
  final String domain;

  static final _hostChars = RegExp(r'^[\p{L}\p{N}.-]+$', unicode: true);
  static final _space = RegExp(r'[\s\x00-\x1f\x7f]');

  /// Null for anything but an http(s) URL with a real host.
  static ChannelLink? parse(String raw) {
    final text = raw.trim();
    if (text.isEmpty || text.length > maxLength || _space.hasMatch(text)) {
      return null;
    }
    final lower = text.toLowerCase();
    final String rest;
    if (lower.startsWith('https://')) {
      rest = text.substring(8);
    } else if (lower.startsWith('http://')) {
      rest = text.substring(7);
    } else {
      return null;
    }
    final end = rest.indexOf(RegExp(r'[/?#\\]'));
    final authority = end < 0 ? rest : rest.substring(0, end);
    if (authority.contains('@')) return null;
    var host = authority;
    final colon = authority.lastIndexOf(':');
    if (colon >= 0) {
      final port = authority.substring(colon + 1);
      if (port.isEmpty || port.length > 5 || int.tryParse(port) == null) {
        return null;
      }
      host = authority.substring(0, colon);
    }
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    host = host.toLowerCase();
    if (host.isEmpty || !host.contains('.') || !_hostChars.hasMatch(host)) {
      return null;
    }
    final labelsOk = host
        .split('.')
        .every((l) => l.isNotEmpty && !l.startsWith('-') && !l.endsWith('-'));
    if (!labelsOk) return null;
    final url = Uri.tryParse(text);
    if (url == null) return null;
    return ChannelLink._(
      url,
      host.startsWith('www.') ? host.substring(4) : host,
    );
  }

  @override
  bool operator ==(Object other) => other is ChannelLink && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => url.toString();
}

/// A run of panel text: plain, bold, a link or a line break.
@immutable
class PanelRun {
  const PanelRun.text(this.text, {this.bold = false}) : link = null;
  const PanelRun.link(this.text, ChannelLink this.link, {this.bold = false});
  const PanelRun.lineBreak() : text = '\n', bold = false, link = null;

  final String text;
  final bool bold;
  final ChannelLink? link;

  bool get isBreak => link == null && text == '\n';
}

/// A paragraph (one item) or a list of items.
@immutable
class PanelBlock {
  const PanelBlock.paragraph(List<PanelRun> runs)
    : items = const [],
      paragraph = runs,
      ordered = false;
  const PanelBlock.list(this.items, {this.ordered = false})
    : paragraph = const [];

  final List<PanelRun> paragraph;
  final List<List<PanelRun>> items;
  final bool ordered;

  bool get isList => items.isNotEmpty;

  Iterable<ChannelLink> get links => [
    ...paragraph,
    for (final i in items) ...i,
  ].map((r) => r.link).whereType<ChannelLink>();
}

/// One panel under the stream.
@immutable
class ChannelPanel {
  const ChannelPanel({
    required this.id,
    this.title,
    this.imageUrl,
    this.link,
    this.body = const [],
  });

  final String id;
  final String? title;

  /// Banner (https).
  final String? imageUrl;

  /// Where the banner leads.
  final ChannelLink? link;
  final List<PanelBlock> body;

  /// The banner's link, then those of the text, without doubles.
  List<ChannelLink> get links =>
      {?link, ...body.expand((b) => b.links)}.toList();
}

/// The panels of a channel as the core gives them.
@immutable
class ChannelPanelsData {
  const ChannelPanelsData({
    required this.panels,
    this.extensionsHidden = 0,
    this.bannerUrl,
  });

  /// The banner over the channel page (https).
  final String? bannerUrl;

  final List<ChannelPanel> panels;

  /// Extension panels left on Twitch.
  final int extensionsHidden;
}

/// Loads the GQL panels of the channel with Twitch user id `channelId`;
/// null: not available (then the Helix description is shown). Set only in
/// full builds, by the core binding of `pa_twitch::panels`; tests set it.
typedef ChannelPanelsLoader = Future<ChannelPanelsData?> Function(
  String channelId,
);

/// The loader of this app; null until the core provides one.
ChannelPanelsLoader? channelPanelsLoader;

/// The GQL panels, or null. Store builds return null before touching the
/// loader: Twitch GQL is full-only (ADR-0011 §5, ADR-0047).
Future<ChannelPanelsData?> loadChannelPanels(
  String? channelId, {
  bool full = AppFlavor.twitchNative,
}) async {
  final load = channelPanelsLoader;
  if (!full || load == null || channelId == null || channelId.isEmpty) {
    return null;
  }
  try {
    return await load(channelId);
  } catch (e) {
    debugPrint('Twitch panels $channelId: $e');
    return null;
  }
}

/// What «Ссылки канала» shows.
@immutable
class ChannelLinksData {
  const ChannelLinksData({
    required this.description,
    this.panels,
    this.extensionsHidden = 0,
  });

  /// The channel description from Helix, with clickable links.
  final List<PanelBlock> description;

  /// GQL panels; null: not available here («Все панели — на Twitch»).
  final List<ChannelPanel>? panels;
  final int extensionsHidden;

  factory ChannelLinksData.of(String? description, ChannelPanelsData? gql) =>
      ChannelLinksData(
        description: descriptionBlocks(description ?? ''),
        panels: gql?.panels,
        extensionsHidden: gql?.extensionsHidden ?? 0,
      );

  bool get fromPanels => panels != null;

  /// Every distinct link: the panels', then the description's.
  List<ChannelLink> get links => {
    for (final p in panels ?? const <ChannelPanel>[]) ...p.links,
    ...description.expand((b) => b.links),
  }.toList();

  /// The number on the «Ссылки канала» tab.
  int get linkCount => links.length;
}

/// The plain-text description with its bare http(s) URLs made links: a
/// paragraph per blank-line group, line breaks kept.
List<PanelBlock> descriptionBlocks(String text) {
  final out = <PanelBlock>[];
  for (final para in text.replaceAll('\r\n', '\n').split('\n\n')) {
    final lines = [
      for (final l in para.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    if (lines.isEmpty) continue;
    final runs = <PanelRun>[];
    for (final (i, line) in lines.indexed) {
      if (i > 0) runs.add(const PanelRun.lineBreak());
      runs.addAll(autolinkRuns(line));
    }
    out.add(PanelBlock.paragraph(runs));
  }
  return out;
}

final _url = RegExp(
  r'https?://[^\s<>"'
  "']+",
  caseSensitive: false,
);

/// [text] split into text and the links of its bare http(s) URLs; a URL
/// that fails [ChannelLink.parse] stays text.
List<PanelRun> autolinkRuns(String text, {bool bold = false}) {
  final runs = <PanelRun>[];
  var at = 0;
  for (final m in _url.allMatches(text)) {
    var raw = m.group(0)!;
    // A sentence's stop or an unbalanced «)» is not part of the link.
    while (raw.isNotEmpty) {
      final last = raw[raw.length - 1];
      final unbalanced =
          last == ')' &&
          '('.allMatches(raw).length < ')'.allMatches(raw).length;
      if ('.,;:!?'.contains(last) || unbalanced) {
        raw = raw.substring(0, raw.length - 1);
      } else {
        break;
      }
    }
    if (raw.isEmpty) continue;
    if (m.start > at) {
      runs.add(PanelRun.text(text.substring(at, m.start), bold: bold));
    }
    final link = ChannelLink.parse(raw);
    runs.add(
      link == null
          ? PanelRun.text(raw, bold: bold)
          : PanelRun.link(raw, link, bold: bold),
    );
    at = m.start + raw.length;
  }
  if (at < text.length) runs.add(PanelRun.text(text.substring(at), bold: bold));
  return runs;
}

/// Opens [link]: the system browser; on a TV (or with no browser) a QR
/// code for the phone.
Future<void> openChannelLink(BuildContext context, ChannelLink link) async {
  final tv = KDensity.of(context).isTv;
  if (!tv && await openExternalLink(link.url)) return;
  if (context.mounted) await showChannelLinkQr(context, link);
}

/// Sends a link to the family's phones (TWI-038); false: sync does not
/// run. Set by the app; null hides «Отправить на телефон».
typedef ChannelLinkToPhone = Future<bool> Function(String url, {String? kind});

/// The app's [ChannelLinkToPhone].
ChannelLinkToPhone? channelLinkToPhone;

/// The QR dialog of [link] (TV, or nothing could open it).
Future<void> showChannelLinkQr(BuildContext context, ChannelLink link) {
  final l = context.l10n;
  return showKDialog<void>(
    context: context,
    builder: (context) {
      final theme = Theme.of(context);
      final url = link.url.toString();
      return AlertDialog(
        key: const ValueKey('twitch-link-qr'),
        title: Text(l.twitchLinksOpenOnPhone),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              QrCodeView(data: url, size: 180),
              const SizedBox(height: 12),
              Text(
                link.domain,
                key: const ValueKey('twitch-link-qr-domain'),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              SelectableText(url, style: theme.textTheme.bodySmall),
              const SizedBox(height: 4),
              Text(l.twitchLinksQrHint, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
        actions: [
          if (channelLinkToPhone case final send?)
            TextButton(
              key: const ValueKey('twitch-link-to-phone'),
              onPressed: () async {
                final sent = await send(url);
                if (!context.mounted) return;
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  SnackBar(
                    content: Text(
                      sent ? l.twitchLinkSentToPhone : l.twitchLinkNotSent,
                    ),
                  ),
                );
                if (sent) Navigator.of(context).pop();
              },
              child: Text(l.twitchLinkSendToPhone),
            ),
          TextButton(
            onPressed: () => copyLink(context, url),
            child: Text(l.twitchCopyLink),
          ),
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.twitchClose),
          ),
        ],
      );
    },
  );
}

/// «Ссылки канала»: the panels (or the description) with a button per
/// link, then «Все панели — на Twitch» / «Расширения — на Twitch».
class ChannelLinksView extends StatelessWidget {
  const ChannelLinksView({
    super.key,
    required this.data,
    required this.channelUrl,
    this.showDescription = true,
  });

  final ChannelLinksData data;

  /// `https://www.twitch.tv/<login>`.
  final String channelUrl;

  /// «О канале» shows the description itself; the chat tab does not.
  final bool showDescription;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final panels = data.panels;
    final descriptionLinks = data.description
        .expand((b) => b.links)
        .toSet()
        .toList();
    final hasDescription = data.description.isNotEmpty;
    return FocusTraversalGroup(
      child: Column(
        key: const ValueKey('twitch-channel-links'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showDescription) ...[
            if (hasDescription)
              for (final b in data.description) ...[
                ConstrainedBox(
                  // A line of text stays readable on a wide window.
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: PanelBlockText(block: b),
                ),
                const SizedBox(height: 8),
              ]
            else
              Text(
                l.twitchChannelNoDescription,
                style: theme.textTheme.bodyMedium,
              ),
          ],
          if (descriptionLinks.isNotEmpty) ...[
            const SizedBox(height: 4),
            ChannelLinkButtons(links: descriptionLinks),
          ],
          if (panels != null && panels.isNotEmpty) ...[
            const SizedBox(height: 16),
            ChannelPanelGrid(panels: panels),
          ],
          if (!showDescription &&
              descriptionLinks.isEmpty &&
              (panels == null || panels.isEmpty))
            Text(
              l.twitchLinksEmpty,
              key: const ValueKey('twitch-links-empty'),
              style: theme.textTheme.bodyMedium,
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (panels == null)
                KButton(
                  key: const ValueKey('twitch-channel-panels'),
                  icon: Icons.dashboard_outlined,
                  label: l.twitchChannelPanelsOnTwitch,
                  onPressed: () => _openOnTwitch(context),
                ),
              if (data.extensionsHidden > 0)
                KButton(
                  key: const ValueKey('twitch-channel-extensions'),
                  icon: Icons.extension_outlined,
                  label: l.twitchLinksExtensionsOnTwitch,
                  onPressed: () => _openOnTwitch(context),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// The channel's «About» on Twitch: the usual «Открыть на Twitch»
  /// dialog (the Twitch app or the browser; a QR code on a TV).
  void _openOnTwitch(BuildContext context) =>
      unawaited(showOpenOnTwitch(context, '$channelUrl/about')); // l10n-ignore
}

/// A focusable button per link: its label and «откроется в браузере ·
/// example.com».
class ChannelLinkButtons extends StatelessWidget {
  const ChannelLinkButtons({super.key, required this.links});

  final List<ChannelLink> links;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final link in links)
        ChannelLinkButton(
          key: ValueKey('twitch-channel-link-$link'),
          link: link,
        ),
    ],
  );
}

/// One link: the address (host and path) and where it opens.
class ChannelLinkButton extends StatelessWidget {
  const ChannelLinkButton({
    super.key,
    required this.link,
    this.label,
    this.wide = false,
  });

  final ChannelLink link;

  /// As wide as the card it stands in.
  final bool wide;

  /// What the streamer called it; null: the address.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final u = link.url;
    final title =
        label ??
        '${link.domain}${u.path == '/' || u.path.isEmpty ? '' : u.path}';
    final where = l.twitchLinksOpensInBrowser(link.domain);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: wide ? double.infinity : (d.isTv ? 420 : 320),
      ),
      child: KFocusable(
        onActivate: () => unawaited(openChannelLink(context, link)),
        radius: 14,
        light: false,
        semanticLabel: '$title, $where',
        builder: (context, focused) {
          final fg = focused ? KColors.focusLabel : theme.colorScheme.onSurface;
          return AnimatedContainer(
            duration: KMotion.focus,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: focused
                  ? KColors.focusFill
                  : theme.colorScheme.onSurface.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(wide ? 14 : 999),
            ),
            child: ExcludeSemantics(
              child: Row(
                mainAxisSize: wide ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  Icon(Icons.link, color: fg, size: d.type.callout + 6),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: fg,
                          ),
                        ),
                        Text(
                          where,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: fg.withValues(alpha: .72),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The panels in columns, as many as fit (DSN-047): one on a phone and in
/// the chat pane, more on a wide window. Each next panel goes to the
/// shortest column, so the order still reads from left to right.
class ChannelPanelGrid extends StatelessWidget {
  const ChannelPanelGrid({super.key, required this.panels});

  final List<ChannelPanel> panels;

  /// Twitch draws panels 320 wide: the banners are made for that.
  static const _column = 300.0;
  static const _maxColumns = 5;

  /// Roughly how tall [p] is, in column widths (a banner's height is known
  /// only once it has loaded, and cards must not jump between columns).
  static double _height(ChannelPanel p) {
    final text = p.body
        .expand((b) => [...b.paragraph, for (final i in b.items) ...i])
        .fold(0, (n, r) => n + r.text.length);
    return .1 +
        (p.imageUrl == null ? 0 : .6) +
        (p.title == null ? 0 : .12) +
        text / 600 +
        p.links.length * .22;
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final gap = d.isPhone ? 12.0 : 16.0;
    final wanted = _column * (d.isTv ? 1.2 : 1);
    return LayoutBuilder(
      builder: (context, box) {
        final fit = ((box.maxWidth + gap) / (wanted + gap)).floor();
        final count = fit.clamp(1, _maxColumns);
        final columns = List.generate(count, (_) => <ChannelPanel>[]);
        final heights = List.filled(count, 0.0);
        for (final p in panels) {
          var at = 0;
          for (var i = 1; i < count; i++) {
            if (heights[i] < heights[at] - .01) at = i;
          }
          columns[at].add(p);
          heights[at] += _height(p);
        }
        return Row(
          key: const ValueKey('twitch-panel-grid'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, column) in columns.indexed) ...[
              if (i > 0) SizedBox(width: gap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (n, p) in column.indexed) ...[
                      if (n > 0) SizedBox(height: gap),
                      ChannelPanelCard(panel: p),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// A panel: the banner from edge to edge (a tap follows its link), heading,
/// text and its link buttons.
class ChannelPanelCard extends StatelessWidget {
  const ChannelPanelCard({super.key, required this.panel});

  final ChannelPanel panel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final image = panel.imageUrl;
    final banner = panel.link;
    final links = panel.links;
    final words = panel.title != null || panel.body.isNotEmpty;
    final hasMore = words || links.isNotEmpty;
    final picture = image == null
        ? null
        : Image(
            image: artworkProvider(image, width: 640),
            width: double.infinity,
            fit: BoxFit.fitWidth,
            semanticLabel: panel.title,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          );
    return Container(
      key: ValueKey('twitch-panel-${panel.id}'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withValues(alpha: .05),
        borderRadius: BorderRadius.circular(KDensity.of(context).cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (picture != null)
            banner == null
                ? picture
                : MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      // The button below says the same to a screen reader.
                      excludeFromSemantics: true,
                      onTap: () => unawaited(openChannelLink(context, banner)),
                      child: picture,
                    ),
                  ),
          if (hasMore)
            Padding(
              padding: EdgeInsets.all(words ? 14 : 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (panel.title case final title?) ...[
                    Text(title, style: theme.textTheme.titleSmall),
                    if (panel.body.isNotEmpty) const SizedBox(height: 6),
                  ],
                  for (final (i, b) in panel.body.indexed) ...[
                    if (i > 0) const SizedBox(height: 6),
                    PanelBlockText(block: b),
                  ],
                  if (words && links.isNotEmpty) const SizedBox(height: 12),
                  for (final (i, link) in links.indexed) ...[
                    if (i > 0) const SizedBox(height: 6),
                    ChannelLinkButton(
                      key: ValueKey('twitch-panel-${panel.id}-link-$link'),
                      link: link,
                      label: link == banner ? panel.title : null,
                      wide: true,
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A paragraph or a list with its links tappable in the text (the buttons
/// next to it are what a remote focuses).
class PanelBlockText extends StatefulWidget {
  const PanelBlockText({super.key, required this.block});

  final PanelBlock block;

  @override
  State<PanelBlockText> createState() => _PanelBlockTextState();
}

class _PanelBlockTextState extends State<PanelBlockText> {
  final _recognizers = <TapGestureRecognizer>[];

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  TapGestureRecognizer _tap(BuildContext context, ChannelLink link) {
    final r = TapGestureRecognizer()
      ..onTap = () => unawaited(openChannelLink(context, link));
    _recognizers.add(r);
    return r;
  }

  TextSpan _span(BuildContext context, List<PanelRun> runs) {
    final theme = Theme.of(context);
    return TextSpan(
      children: [
        for (final r in runs)
          if (r.link case final link?)
            TextSpan(
              text: r.text,
              style: TextStyle(
                color: theme.colorScheme.primary,
                decoration: TextDecoration.underline,
                fontWeight: r.bold ? FontWeight.w700 : null,
              ),
              recognizer: _tap(context, link),
            )
          else
            TextSpan(
              text: r.text,
              style: r.bold
                  ? const TextStyle(fontWeight: FontWeight.w700)
                  : null,
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final style = Theme.of(context).textTheme.bodyMedium;
    final b = widget.block;
    if (!b.isList) return Text.rich(_span(context, b.paragraph), style: style);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, item) in b.items.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 24,
                  child: Text(b.ordered ? '${i + 1}.' : '•', style: style),
                ),
                Expanded(child: Text.rich(_span(context, item), style: style)),
              ],
            ),
          ),
      ],
    );
  }
}

/// The «Ссылки канала» tab title for the chat pane: a chain, the name and
/// the number of links (TWI-038 and the player's chat use it).
class ChannelLinksTabLabel extends StatelessWidget {
  const ChannelLinksTabLabel({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Semantics(
      label: l.twitchLinksTabCount(count),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.link, size: 18),
          const SizedBox(width: 6),
          Text(l.twitchLinksTab),
          if (count > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$count',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onPrimary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
