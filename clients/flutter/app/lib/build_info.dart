// SPDX-License-Identifier: MPL-2.0

import 'branding.dart';
import 'flavor.dart';

const _builtVersion = String.fromEnvironment(
  'KINOLUNE_VERSION',
  defaultValue: kAppVersion,
);
const _buildNumber = String.fromEnvironment('KINOLUNE_BUILD_NUMBER');

/// The full version of this build (BUG-024): `KINOLUNE_VERSION` of the
/// release workflow with its pre-release (`0.1.0-alpha.19`) and the build
/// number (`KINOLUNE_BUILD_NUMBER`, the workflow run) after `+`:
/// `0.1.0-alpha.19+50`. [kAppVersion] in local and test builds.
const kBuildVersion = _buildNumber == ''
    ? _builtVersion
    : '$_builtVersion+$_buildNumber';

/// [version] as a store shows it: `0.1.0-alpha.19+50` is `0.1.0 (50)`. The
/// App Store takes no app that calls itself an alpha (guideline 2.2).
String storeVersionText(String version) {
  final m = RegExp(r'^([^-+]+)(?:-[^+]*)?(?:\+(.+))?$').firstMatch(version);
  if (m == null) return version;
  final build = m.group(2);
  return build == null ? m.group(1)! : '${m.group(1)} ($build)';
}

/// What About shows of this build (UI-016): the app version, the Dart
/// flavor and capabilities (ADR-0041) and, when the Rust core is loaded,
/// its version, flavor and capabilities (`coreVersion()`, `buildFlavor()`,
/// `buildCapabilities()` from pa_core).
class BuildInfo {
  const BuildInfo({
    this.appVersion = kBuildVersion,
    this.flavor = AppFlavor.name,
    this.capabilities = AppFlavor.capabilities,
    this.coreVersion,
    this.coreFlavor,
    this.coreCapabilities,
  });

  /// [kBuildVersion]: what «Состояние» and the diagnostic report show.
  final String appVersion;

  /// [appVersion] for a person: About and Settings.
  String get shownVersion =>
      flavor == 'store' ? storeVersionText(appVersion) : appVersion;

  /// `store` or `full` (`KINOLUNE_FLAVOR`).
  final String flavor;
  final List<String> capabilities;

  /// Null when the app runs without the native core (v0 fallback, tests).
  final String? coreVersion;
  final String? coreFlavor;
  final List<String>? coreCapabilities;

  /// The Dart half disagrees with the core (a packaging error, CORE-013).
  bool get mismatch => coreFlavor != null && coreFlavor != flavor;
}
