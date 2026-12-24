// SPDX-License-Identifier: MPL-2.0

import 'endpoints.dart';

/// Product name shown in the UI. Working name per ADR-0011 (DEC-004); change it
/// here only. Native launch labels (AndroidManifest `android:label`, GTK window
/// title in linux/runner/my_application.cc) must be kept in sync.
const kAppName = 'Kinolune';

/// Shown in About. Keep in sync with `version:` in pubspec.yaml.
const kAppVersion = '0.1.0';

const kRepoUrl = 'https://github.com/DenisHumen/kinolune';
const kTmdbUrl = 'https://www.themoviedb.org';

/// Attribution required by the TMDB API terms of use.
const kTmdbNotice =
    'This product uses the TMDB API but is not endorsed or certified by TMDB.';

const kMusicBrainzUrl = 'https://musicbrainz.org';

/// Open Library: book descriptions and covers of audiobooks (MUS-019).
const kOpenLibraryUrl = 'https://openlibrary.org';

/// META-012: TVmaze (CC BY-SA, link required), TheTVDB, Fanart.tv,
/// OpenSubtitles.
const kTvmazeUrl = 'https://www.tvmaze.com';

/// META-043: Wikidata (CC0), Wikipedia (CC BY-SA) and Commons.
const kWikimediaUrl = 'https://www.wikidata.org';
const kTvdbUrl = 'https://thetvdb.com';
const kFanartUrl = 'https://fanart.tv';
const kOpenSubtitlesUrl = 'https://www.opensubtitles.com';

/// Privacy policy and third-party notices in the repository (About, Privacy).
const kPrivacyPolicyUrl = '$kRepoUrl/blob/main/docs/legal/privacy-policy.md';

/// Terms of the paid subscription, linked from the paywall (SUB-016, App
/// Store Guideline 3.1.2). A draft until SUB-017 publishes them on the site.
const kPlusTermsUrl = '$kRepoUrl/blob/main/docs/legal/kinolune-plus-terms.md';
const kThirdPartyNoticesUrl =
    '$kRepoUrl/blob/main/packaging/app/THIRD-PARTY-NOTICES.md';

/// A way to support the project with a voluntary donation (STRATEGY §4).
class DonationLink {
  const DonationLink(this.platform, this.url);

  /// Platform name, shown as is (a brand name, not translated).
  final String platform;

  /// Link to the project's page there; empty = not set up, not shown.
  final String url;
}

/// Donation links, shown in About only in the `full` flavor
/// (`AppFlavor.donationLinks`, ADR-0007, ADR-0041): app stores restrict
/// them. Read only behind that constant, so store builds do not contain
/// them (tools/flavor/check-artifacts.sh greps for the platforms' domains).
///
/// PLACEHOLDERS: the project's accounts are the owner's decision. Fill the
/// URLs in; a link with an empty URL stays hidden.
const kDonationLinks = <DonationLink>[
  DonationLink('GitHub Sponsors', ''),
  DonationLink('Open Collective', ''),
  DonationLink('Liberapay', ''),
  DonationLink('Ko-fi', ''),
];

/// The subscription's checkout on the site (SUB-010, ADR-0218): Paddle
/// Billing, full builds only. Read only by `billing/plus_checkout.dart`
/// behind `StorePayments.externalPaymentLinks`, so store builds do not
/// contain it (tools/flavor/full-only-patterns.txt has the path).
const kPlusCheckoutSite = KinoluneEndpoints.site;
const kPlusCheckoutPath = 'plus/checkout/';

/// Name of the paid subscription (ADR-0136, STRATEGY §12). Shown only by
/// `widgets/kinolune_plus.dart`, and not before the launch (M13).
const kPlusName = 'Kinolune+';
