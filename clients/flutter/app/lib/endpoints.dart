// SPDX-License-Identifier: MPL-2.0
//
// Addresses of the project's own services, in one place (ADR-0226,
// SUB-034). The only Dart file of the app that may name `kinolune.com`
// (tools/ci/check_domain.py fails CI otherwise); the core's twin is the
// `pa-endpoints` crate. What switches once the DNS is live:
// docs/dev/endpoints.md.

/// Where our services live. Three groups:
///
/// - built into the app, Kinolune+ only (ADR-0136, ADR-0228): [api] and
///   [relayDefaults]; free features never use them;
/// - everything else of Kinolune+ comes from the discovery document
///   (`GET {api}/v1/endpoints`), parsed by the core (`pa-endpoints`);
/// - static hosting in use today: GitHub Pages ([pages], [site]). The
///   `planned*` addresses on `kinolune.com` are not used by any request
///   until the owner creates their DNS records (2026-12-08: none yet).
abstract final class KinoluneEndpoints {
  /// The project's domain.
  static const domain = 'kinolune.com';

  /// Entry point of the app into our backend (account, subscription,
  /// discovery document). The value for `KINOLUNE_ACCOUNT_URL` once
  /// Kinolune+ launches (M13); until then the define stays empty and the
  /// app has no backend at all ([AppConfig.accountBackendUrl]).
  static const api = 'https://api.kinolune.com';

  /// Path of the discovery document under [api].
  static const discoveryPath = 'v1/endpoints';

  /// Our iroh relays for access from outside the home (ADR-0225), Kinolune+.
  static const relayDefaults = <String>['https://relay.kinolune.com'];

  /// Host of the project's GitHub Pages: the `parent` of the Twitch embed
  /// page and, today, the site.
  static const pagesHost = 'denishumen.github.io';

  /// Root of the project's GitHub Pages.
  static const pages = 'https://$pagesHost/kinolune';

  /// The site **now** (checkout of Kinolune+, links to pages of the site).
  /// Switch to [plannedSite] once `kinolune.com` serves the site.
  static const site = pages;

  /// The site on our domain (`www` redirects here), live since 2026-12.
  static const plannedSite = 'https://kinolune.com';

  /// Documentation and guides; not live yet.
  static const plannedDocs = 'https://docs.kinolune.com';

  /// Builds (redirects to GitHub Releases at first); not live yet.
  static const plannedDownload = 'https://download.kinolune.com';

  /// Whether [url] is HTTPS on [domain] or one of its subdomains.
  static bool isOurs(Uri url) {
    if (url.scheme != 'https' || url.userInfo.isNotEmpty || url.hasPort) {
      return false;
    }
    var host = url.host.toLowerCase();
    if (host.endsWith('.')) host = host.substring(0, host.length - 1);
    if (host == domain) return true;
    if (!host.endsWith('.$domain')) return false;
    final sub = host.substring(0, host.length - domain.length - 1);
    // Same rule as `pa_endpoints::is_ours`: non-empty ASCII labels.
    return sub.isNotEmpty && sub.split('.').every(_label.hasMatch);
  }

  static final _label = RegExp(r'^[a-z0-9-]+$');
}
