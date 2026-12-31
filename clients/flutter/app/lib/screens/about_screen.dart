// SPDX-License-Identifier: MPL-2.0
//
// About (UI-016): version, build flavor and capabilities (ADR-0041), the
// source code, licences (the licence page, the LGPL libraries with their
// source), attributions (TMDB, MusicBrainz, Twitch) and — in the full
// flavor only — donation links (STRATEGY §4: app stores restrict them);
// updates (PKG-018).

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent;

import '../branding.dart';
import '../build_info.dart';
import '../features/updates/update_section.dart';
import '../flavor.dart';
import '../l10n/l10n.dart';
import '../licenses.dart' show kAnimeOfflineDatabaseUrl;
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';
import 'licences_screen.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key, this.donationLinks});

  /// Overrides [kDonationLinks] (tests). Shown only when the build has the
  /// `donation-links` capability, whatever is passed here.
  final List<DonationLink>? donationLinks;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final info = Services.of(context).buildInfo;
    void open(Widget page) =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => page));
    final wide =
        KDensity.of(context).isTv ||
        MediaQuery.sizeOf(context).width >= SettingsPage.besideFrom + 80;
    // The remote cannot scroll the half of the moon: large words about the
    // app stand over the rows then, which scroll.
    final apart =
        KDensity.of(context).isTv &&
        MediaQuery.textScalerOf(context).scale(10) > 11;
    // A node of its own: a screen reader would read it as a part of the
    // account button below.
    final head = Semantics(
      container: true,
      child: _Masthead(version: info.shownVersion, words: !apart),
    );
    return SettingsPage(
      scrollKey: const ValueKey('about-page'),
      title: l.settingsAboutTitle,
      beside: wide ? head : null,
      children: [
        if (!wide) ...[head, const SizedBox(height: 28)],
        if (apart)
          Padding(
            padding: const EdgeInsets.only(bottom: 22),
            child: SettingsNote(l.aboutDescription(kAppName)),
          ),
        // SUB-002: the account place, hidden until M13.
        const Padding(
          padding: EdgeInsets.only(bottom: 20),
          child: KinolunePlusAccountSlot(),
        ),
        // PKG-018: check and install (full), or the store (store).
        if (AppFlavor.selfUpdate)
          UpdatesSection(controller: Services.of(context).updates)
        else
          const NoSelfUpdateSection(),
        // The page and the moon say the name already.
        SettingsPageTitle(
          title: l.settingsAboutApp(kAppName),
          child: SettingsSection(
            key: const ValueKey('about-more'),
            title: l.settingsAboutApp(kAppName),
            // TMDB asks for this sentence where the app speaks of itself.
            subtitle: l.commonTmdbNotice,
            children: [
              SettingsLinkTile(
                key: const ValueKey('about-repo'),
                icon: Icons.public,
                title: l.aboutSourceCode,
                url: kRepoUrl,
                subtitle: kRepoUrl.replaceFirst('https://', ''),
              ),
              SettingsTile(
                key: const ValueKey('about-licences'),
                icon: Icons.gavel_outlined,
                title: l.aboutLicensesTitle,
                value: 'MPL-2.0', // l10n-ignore: licence name
                onTap: () => open(const LicencesScreen()),
              ),
              SettingsTile(
                key: const ValueKey('about-attribution'),
                icon: Icons.copyright,
                title: l.aboutAttributionTitle,
                onTap: () => open(const AttributionsScreen()),
              ),
              // App Store 5.1.1: the policy is easy to find in the app itself.
              SettingsLinkTile(
                key: const ValueKey('about-privacy'),
                icon: Icons.policy_outlined,
                title: l.settingsPrivacyPolicy,
                url: privacyPolicyUrl(l.localeName).toString(),
                subtitle: privacyPolicyUrl(l.localeName).host,
              ),
              SettingsLinkTile(
                key: const ValueKey('about-terms'),
                icon: Icons.description_outlined,
                title: l.plusPaywallTerms,
                url: plusTermsUrl(l.localeName).toString(),
                subtitle: plusTermsUrl(l.localeName).host,
              ),
              SettingsTile(
                key: const ValueKey('about-build-open'),
                icon: Icons.build_circle_outlined,
                title: l.aboutBuildTitle,
                onTap: () => open(const AboutBuildScreen()),
              ),
            ],
          ),
        ),
        if (AppFlavor.donationLinks)
          _DonationSection(links: donationLinks ?? kDonationLinks),
      ],
    );
  }
}

/// The glass moon, the name, the version and one sentence about the app.
class _Masthead extends StatelessWidget {
  const _Masthead({required this.version, this.words = true});

  final String version;

  /// With the sentence about the app.
  final bool words;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final d = KDensity.of(context);
    return Column(
      children: [
        SizedBox(height: d.isTv ? 4 : 12),
        PaCrescent(size: d.isTv ? 128 : 168),
        SizedBox(height: d.isTv ? 10 : 18),
        Text(kAppName, style: theme.displayMedium),
        const SizedBox(height: 4),
        Text(
          l.aboutVersion(version),
          style: theme.bodyMedium?.copyWith(color: KColors.textSecondary),
        ),
        if (words) ...[
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              l.aboutDescription(kAppName),
              textAlign: TextAlign.center,
              style: d.isTv
                  ? theme.bodyMedium?.copyWith(color: KColors.textSecondary)
                  : settingsLeadStyle(context),
            ),
          ),
        ],
      ],
    );
  }
}

/// «Эта сборка» on a page of its own.
class AboutBuildScreen extends StatelessWidget {
  const AboutBuildScreen({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    icon: Icons.build_circle_outlined,
    title: context.l10n.aboutBuildTitle,
    children: [_BuildSection(info: Services.of(context).buildInfo)],
  );
}

/// Version, flavor and capabilities of the Dart half and of the core.
class _BuildSection extends StatelessWidget {
  const _BuildSection({required this.info});

  final BuildInfo info;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    String flavor(String name) => switch (name) {
      'full' => l.aboutFlavorFull(name),
      _ => l.aboutFlavorStore(name),
    };
    String capabilities(List<String> ids) => ids.isEmpty
        ? l.aboutCapabilitiesNone
        : [
            for (final id in ids)
              switch (id) {
                'twitch-native' => l.aboutCapTwitchNative,
                'twitch-archive' => l.aboutCapTwitchArchive,
                'donation-links' => l.aboutCapDonationLinks,
                'self-update' => l.aboutCapSelfUpdate,
                _ => id,
              },
          ].join(', ');
    final core = info.coreVersion;
    return SettingsPageTitle(
      title: l.aboutBuildTitle,
      child: SettingsSection(
        key: const ValueKey('about-build'),
        title: l.aboutBuildTitle,
        children: [
          SettingsTile(
            icon: Icons.tag,
            title: l.aboutInfoVersion,
            value: info.shownVersion,
          ),
          SettingsTile(
            key: const ValueKey('about-flavor'),
            icon: Icons.category_outlined,
            title: l.aboutInfoFlavor,
            value: flavor(info.flavor),
          ),
          SettingsTile(
            key: const ValueKey('about-capabilities'),
            icon: Icons.extension_outlined,
            title: l.aboutInfoCapabilities,
            value: capabilities(info.capabilities),
          ),
          SettingsTile(
            key: const ValueKey('about-core'),
            icon: Icons.memory,
            title: l.aboutInfoCore,
            value: core == null
                ? l.aboutCoreMissing
                : l.aboutCoreLine(core, flavor(info.coreFlavor ?? info.flavor)),
          ),
          if (info.mismatch)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              child: Text(
                l.aboutFlavorMismatch(info.coreFlavor!),
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: KColors.statusProblem),
              ),
            ),
        ],
      ),
    );
  }
}

/// Donation links (full flavor only; the caller checks the capability).
class _DonationSection extends StatelessWidget {
  const _DonationSection({required this.links});

  final List<DonationLink> links;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shown = [
      for (final link in links)
        if (link.url.isNotEmpty) link,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    return SettingsSection(
      key: const ValueKey('about-donations'),
      icon: Icons.favorite_outline,
      title: l.aboutSupportTitle,
      subtitle: l.aboutSupportBody(kAppName),
      children: [
        for (final link in shown)
          SettingsLinkTile(
            icon: Icons.volunteer_activism_outlined,
            title: link.platform,
            url: link.url,
          ),
      ],
    );
  }
}

/// TMDB (required by its API terms), MusicBrainz, Twitch and the others: who
/// gave what, in plain rows. The address of each is behind its row.
class AttributionsScreen extends StatelessWidget {
  const AttributionsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsPage(
      scrollKey: const ValueKey('attributions-page'),
      icon: Icons.copyright,
      title: l.aboutAttributionTitle,
      children: [
        SettingsRows(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const TmdbAttribution(),
              _Attribution(
                mark: 'MusicBrainz', // l10n-ignore: brand name
                heading: l.aboutMusicBrainzHeading,
                notice: l.aboutMusicBrainzNotice,
                url: kMusicBrainzUrl,
              ),
              // MUS-019: audiobook descriptions and covers.
              _Attribution(
                mark: 'Open Library', // l10n-ignore: brand name
                heading: l.aboutOpenLibraryHeading,
                notice: l.aboutOpenLibraryNotice,
                url: kOpenLibraryUrl,
              ),
              // META-012: TVmaze (CC BY-SA 4.0), TheTVDB, Fanart.tv, OpenSubtitles.
              _Attribution(
                mark: 'TVmaze', // l10n-ignore: brand name
                heading: l.aboutTvmazeHeading,
                notice: l.aboutTvmazeNotice,
                url: kTvmazeUrl,
              ),
              _Attribution(
                mark: 'TheTVDB', // l10n-ignore: brand name
                heading: l.aboutTvdbHeading,
                notice: l.aboutTvdbNotice,
                url: kTvdbUrl,
              ),
              _Attribution(
                mark: 'Fanart.tv', // l10n-ignore: brand name
                heading: l.aboutFanartHeading,
                notice: l.aboutFanartNotice,
                url: kFanartUrl,
              ),
              _Attribution(
                mark: 'OpenSubtitles', // l10n-ignore: brand name
                heading: l.aboutOpenSubtitlesHeading,
                notice: l.aboutOpenSubtitlesNotice,
                url: kOpenSubtitlesUrl,
              ),
              // META-043: rare films and series.
              _Attribution(
                mark: 'Wikimedia', // l10n-ignore: brand name
                heading: l.aboutWikimediaHeading,
                notice: l.aboutWikimediaNotice,
                url: kWikimediaUrl,
              ),
              // META-030: the bundled anime database (ODbL attribution).
              _Attribution(
                mark: 'anime-offline-database', // l10n-ignore: name
                heading: l.aboutAnimeDbHeading,
                notice: '${l.aboutAnimeDbNotice} ${l.aboutAnimeListsNotice}',
                url: kAnimeOfflineDatabaseUrl,
              ),
              // META-041: the models that translate titles for the search.
              _Attribution(
                mark: 'Firefox Translations', // l10n-ignore: brand name
                heading: 'MPL-2.0', // l10n-ignore: licence name
                notice: l.aboutTitleModelsNotice,
                url: 'https://github.com/mozilla/translations', // l10n-ignore: URL
              ),
              _Attribution(
                mark: 'Twitch', // l10n-ignore: brand name
                heading: l.aboutTwitchHeading,
                notice: l.aboutTwitchNotice(kAppName),
              ),
              // SYNC-011: Trakt asks for this sentence (API use policy).
              _Attribution(
                mark: 'Trakt', // l10n-ignore: brand name
                heading: 'Trakt', // l10n-ignore: brand name
                notice: l.traktNotEndorsed,
                url: 'https://trakt.tv', // l10n-ignore: URL
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// TMDB attribution required by the API terms. The official TMDB logo is a
/// third-party brand asset: it is added only via design/LICENSES.md (DSN-007),
/// until then its name stands as text.
class TmdbAttribution extends StatelessWidget {
  const TmdbAttribution({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return _Attribution(
      mark: 'TMDB', // l10n-ignore: brand name
      heading: l.aboutTmdbHeading,
      notice: l.commonTmdbNotice,
      url: kTmdbUrl,
    );
  }
}

/// The name of the source (no third-party logos, AGENTS.md), what comes from
/// it and the notice; the row copies the address.
class _Attribution extends StatelessWidget {
  const _Attribution({
    required this.mark,
    required this.heading,
    required this.notice,
    this.url,
  });

  final String mark;
  final String heading;
  final String notice;
  final String? url;

  @override
  Widget build(BuildContext context) {
    final value = heading == mark ? null : heading;
    return url == null
        ? SettingsTile(
            icon: Icons.copyright,
            title: mark,
            value: value,
            subtitle: notice,
            subtitleLines: 12,
          )
        : SettingsLinkTile(
            icon: Icons.copyright,
            title: mark,
            value: value,
            subtitle: notice,
            subtitleLines: 12,
            url: url!,
          );
  }
}
