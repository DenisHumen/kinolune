// SPDX-License-Identifier: MPL-2.0
//
// About → Licences (DSN-054): the native libraries with their source, the
// notices, and every open-source package of the app with its licence text,
// in the app's own look instead of Flutter's stock page. The texts come from
// [LicenseRegistry] and are shown as they are.

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../branding.dart';
import '../l10n/l10n.dart';
import '../licenses.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/key_scroll.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';

/// The packages of the app by name, each with its licence entries.
Future<List<(String, List<LicenseEntry>)>> loadLicences() async {
  final all = <String, List<LicenseEntry>>{};
  await for (final entry in LicenseRegistry.licenses) {
    for (final name in entry.packages) {
      (all[name] ??= []).add(entry);
    }
  }
  final names = all.keys.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  // The app itself comes first.
  if (names.remove(kAppName)) names.insert(0, kAppName);
  return [for (final n in names) (n, all[n]!)];
}

class LicencesScreen extends StatefulWidget {
  const LicencesScreen({super.key});

  @override
  State<LicencesScreen> createState() => _LicencesScreenState();
}

class _LicencesScreenState extends State<LicencesScreen> {
  late final Future<List<(String, List<LicenseEntry>)>> _all = loadLicences();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsPage(
      scrollKey: const ValueKey('licences-page'),
      icon: Icons.gavel_outlined,
      title: l.aboutLicensesTitle,
      children: [
        SettingsSection(
          key: const ValueKey('about-native'),
          title: l.aboutNativeTitle,
          subtitle: l.aboutNativeBody,
          children: [
            for (final c in kNativeComponents) ...[
              SettingsLinkTile(
                key: ValueKey('about-native-${c.name}'),
                icon: Icons.memory,
                title: c.name,
                value: c.licence,
                url: c.source,
                subtitle: '${l.aboutNativeSource}: ${_short(c.source)}',
              ),
              SettingsLinkTile(
                key: ValueKey('about-native-recipe-${c.name}'),
                icon: Icons.build_outlined,
                title: l.aboutNativeRecipeOf(c.name),
                url: c.recipe,
                subtitle: _short(c.recipe),
              ),
            ],
            SettingsLinkTile(
              key: const ValueKey('about-third-party'),
              icon: Icons.article_outlined,
              title: l.aboutThirdPartyNotices,
              url: kThirdPartyNoticesUrl,
              subtitle: _short(kThirdPartyNoticesUrl),
            ),
          ],
        ),
        FutureBuilder(
          future: _all,
          builder: (context, found) {
            final all = found.data;
            if (all == null) {
              return const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: PaMoonRing(busy: true)),
              );
            }
            return SettingsSection(
              key: const ValueKey('about-packages'),
              title: l.aboutLicenses,
              children: [
                for (final (name, entries) in all)
                  SettingsTile(
                    key: ValueKey('licence-$name'),
                    icon: Icons.description_outlined,
                    title: name,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            LicenceTextScreen(name: name, entries: entries),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

String _short(String url) => url.replaceFirst('https://', '');

/// The licence texts of one package.
class LicenceTextScreen extends StatefulWidget {
  const LicenceTextScreen({
    super.key,
    required this.name,
    required this.entries,
  });

  final String name;
  final List<LicenseEntry> entries;

  @override
  State<LicenceTextScreen> createState() => _LicenceTextScreenState();
}

class _LicenceTextScreenState extends State<LicenceTextScreen> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return SettingsPage(
      key: const ValueKey('licence-text'),
      icon: Icons.description_outlined,
      title: widget.name,
      controller: _scroll,
      maxWidth: 680,
      children: [
        KeyScroll(
          controller: _scroll,
          autofocus: KDensity.of(context).isTv,
          child: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, entry) in widget.entries.indexed) ...[
                  if (i > 0)
                    Divider(height: 49, thickness: .5, color: KColors.stroke),
                  for (final p in entry.paragraphs)
                    Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: p.indent == LicenseParagraph.centeredIndent
                            ? 0
                            : 16.0 * p.indent,
                        bottom: 12,
                      ),
                      child: Text(
                        p.text,
                        textAlign: p.indent == LicenseParagraph.centeredIndent
                            ? TextAlign.center
                            : TextAlign.start,
                        style: theme.bodyMedium?.copyWith(
                          color: KColors.textSecondary,
                          height: 1.5,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
