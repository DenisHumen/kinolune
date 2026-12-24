// SPDX-License-Identifier: MPL-2.0
//
// Settings → Library → «Ключи и аккаунты» (DSN-054): the user's own keys and
// logins for the sources of posters and descriptions, together on one page.
// Everything works without them, so they do not stand between the settings
// everybody uses. A field is kept when it is left; there is no «Save».

import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../subtitles/opensubtitles_section.dart';
import '../widgets/settings_field.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';
import 'ai_fallback_settings.dart';

class SettingsKeysScreen extends StatelessWidget {
  const SettingsKeysScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsPage(
      scrollKey: const ValueKey('settings-keys'),
      icon: Icons.key_outlined,
      title: l.settingsKeysTitle,
      about: l.settingsKeysAbout,
      // A field in focus opens the keyboard of a TV by itself.
      focusFirst: false,
      children: [
        const _ProviderKeys(),
        // META-011: the optional AniDB account, desktops only.
        if (AppServices.anidbAvailable) const _AnidbAccount(),
        // PLAY-008: the same section as under Playback → Subtitles.
        const OpenSubtitlesSection(),
        // META-020: the opt-in LLM fallback of recognition.
        const AiFallbackSettingsForm(),
      ],
    );
  }
}

/// TMDB, and the user's own TheTVDB key and personal Fanart.tv key
/// (META-012). All optional: TVmaze, Fanart.tv (with the app's project key)
/// and the OpenSubtitles fingerprint lookup work without them.
class _ProviderKeys extends StatefulWidget {
  const _ProviderKeys();

  @override
  State<_ProviderKeys> createState() => _ProviderKeysState();
}

class _ProviderKeysState extends State<_ProviderKeys> {
  final _tmdb = TextEditingController();
  final _tvdb = TextEditingController();
  final _tvdbPin = TextEditingController();
  final _fanart = TextEditingController();
  AppServices? _services;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services != null) return;
    final services = _services = Services.read(context);
    services.tmdbKey().then((k) {
      if (mounted && k != null) _tmdb.text = k;
    });
    services.extraProviderKeys().then((k) {
      if (!mounted) return;
      _tvdb.text = k.tvdb ?? '';
      _tvdbPin.text = k.tvdbPin ?? '';
      _fanart.text = k.fanart ?? '';
    });
  }

  @override
  void dispose() {
    _tmdb.dispose();
    _tvdb.dispose();
    _tvdbPin.dispose();
    _fanart.dispose();
    super.dispose();
  }

  Future<bool> _keepExtra() async {
    await _services!.setExtraProviderKeys(
      tvdb: _tvdb.text,
      tvdbPin: _tvdbPin.text,
      fanart: _fanart.text,
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          key: const ValueKey('settings-tmdb'),
          title: 'The Movie Database', // l10n-ignore: brand name
          subtitle: '${l.settingsTmdbSubtitle(kAppName)} ${l.commonTmdbNotice}',
          children: [
            SettingsField(
              fieldKey: const ValueKey('settings-tmdb-key'),
              label: l.settingsTmdbKeyLabel,
              hint: l.settingsTmdbHint,
              controller: _tmdb,
              secret: true,
              onSave: () async {
                await _services!.setTmdbKey(_tmdb.text);
                return true;
              },
            ),
          ],
        ),
        SettingsSection(
          key: const ValueKey('settings-extra-providers'),
          title: l.settingsExtraProvidersTitle,
          subtitle: l.settingsExtraProvidersHint,
          children: [
            SettingsField(
              fieldKey: const ValueKey('settings-tvdb-key'),
              label: l.settingsTvdbKeyLabel,
              hint: l.settingsTvdbHint,
              controller: _tvdb,
              secret: true,
              onSave: _keepExtra,
            ),
            SettingsField(
              fieldKey: const ValueKey('settings-tvdb-pin'),
              label: l.settingsTvdbPinLabel,
              hint: l.settingsTvdbPinHint,
              controller: _tvdbPin,
              secret: true,
              onSave: _keepExtra,
            ),
            SettingsField(
              fieldKey: const ValueKey('settings-fanart-key'),
              label: l.settingsFanartKeyLabel,
              hint: l.settingsFanartHint,
              controller: _fanart,
              secret: true,
              onSave: _keepExtra,
            ),
          ],
        ),
      ],
    );
  }
}

/// The user's AniDB account (META-011): with it the desktop recognises
/// anime by the file's ed2k hash through AniDB, and the hash wins over the
/// name. Optional; kept in the secure store.
class _AnidbAccount extends StatefulWidget {
  const _AnidbAccount();

  @override
  State<_AnidbAccount> createState() => _AnidbAccountState();
}

class _AnidbAccountState extends State<_AnidbAccount> {
  final _user = TextEditingController();
  final _password = TextEditingController();
  AppServices? _services;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services != null) return;
    final services = _services = Services.read(context);
    services.anidbAccount().then((a) {
      if (!mounted) return;
      _user.text = a.user ?? '';
      _password.text = a.password ?? '';
    });
  }

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  /// The store takes the login with its password; with either of them gone
  /// it forgets the account.
  Future<bool> _keep() async {
    final empty = _user.text.trim().isEmpty && _password.text.isEmpty;
    final whole = _user.text.trim().isNotEmpty && _password.text.isNotEmpty;
    await _services!.setAnidbAccount(
      user: _user.text,
      password: _password.text,
    );
    return empty || whole;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-anidb'),
      title: l.settingsAnidbTitle,
      subtitle: l.settingsAnidbHint,
      children: [
        SettingsField(
          fieldKey: const ValueKey('settings-anidb-user'),
          label: l.settingsAnidbUser,
          controller: _user,
          onSave: _keep,
        ),
        SettingsField(
          fieldKey: const ValueKey('settings-anidb-password'),
          label: l.settingsAnidbPassword,
          controller: _password,
          secret: true,
          onSave: _keep,
        ),
      ],
    );
  }
}
