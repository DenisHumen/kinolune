// SPDX-License-Identifier: MPL-2.0
//
// UI strings (UI-020). Messages live in app_<locale>.arb next to this file;
// `flutter pub get` generates app_localizations*.dart (not committed).
// Use `context.l10n.someKey` in widgets; never hardcode user-facing text
// (test/l10n_test.dart scans lib/ for it).

import 'package:flutter_localizations/flutter_localizations.dart' as sdk;
import 'package:material_ui/material_ui.dart';

import '../integration/player.dart';
import 'app_localizations.dart';

export 'app_localizations.dart';

extension L10nContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// The names the app itself gives a new «Личное» and the folder on the
/// device, in every language. They are stored in the language of that moment,
/// on this device or on another one of the family.
final Map<String, String Function(AppLocalizations)> _defaultNames = {
  for (final locale in AppLocalizations.supportedLocales)
    for (final name in [
      (AppLocalizations l) => l.filesPersonalName,
      (AppLocalizations l) => l.filesStorageDevice,
    ])
      name(lookupAppLocalizations(locale)): name,
};

final Set<String> _ownFolderNames = {
  for (final locale in AppLocalizations.supportedLocales)
    lookupAppLocalizations(locale).filesStorageDevice,
};

/// Whether the app itself gave [stored] to its folder on the device.
bool isOwnFolderName(String stored) => _ownFolderNames.contains(stored);

extension PlaceNames on AppLocalizations {
  /// How a library or a source called [stored] is shown (BUG-437): a name
  /// the app gave follows the language, a name of the user stays as it is.
  String placeName(String stored) =>
      _defaultNames[stored]?.call(this) ?? stored;
}

/// Android's standard pseudo-locale: accented, ~40 % longer English generated
/// from app_en.arb by `dart run tool/pseudo_l10n.dart`. Offered in Settings in
/// debug builds; also picked when the device itself is set to en-XA.
const kPseudoLocale = Locale('en', 'XA');

/// Delegates for MaterialApp: our strings, the player's own strings
/// (pa_player, en/ru/uk, UI-023) plus Material/Cupertino/Widgets strings from
/// material_ui (the generated `localizationsDelegates` list points at the
/// flutter_localizations copy of the Material delegate, which the
/// material_ui widgets do not read). The player is written with the widgets of
/// `flutter/material.dart`: they read that copy, and without it the menu over
/// selected text breaks there (BUG-608).
const List<LocalizationsDelegate<Object?>> kLocalizationsDelegates = [
  AppLocalizations.delegate,
  PaPlayerStrings.delegate,
  ...GlobalMaterialLocalizations.delegates,
  // Until pa_player is drawn with material_ui as well.
  // ignore: deprecated_member_use
  sdk.GlobalMaterialLocalizations.delegate,
  // ignore: deprecated_member_use
  sdk.GlobalCupertinoLocalizations.delegate,
];

/// `en`, `ru`, `uk`, `en-XA`.
String localeTag(Locale l) => l.toLanguageTag();

/// Language of provider metadata (TMDB titles and overviews) for the UI
/// language [l]: `ru-RU` for Russian, `uk-UA` for Ukrainian (UI-052),
/// `en-US` otherwise (English, the pseudo-locale and system languages the app
/// falls back to English for).
String metadataLanguageFor(Locale l) => switch (l.languageCode) {
  'ru' => 'ru-RU',
  'uk' => 'uk-UA',
  _ => 'en-US',
};

/// Parses [localeTag]; null for empty or unsupported tags.
Locale? parseLocaleTag(String? tag) {
  if (tag == null || tag.isEmpty) return null;
  for (final l in AppLocalizations.supportedLocales) {
    if (l.toLanguageTag() == tag) return l;
  }
  return null;
}
