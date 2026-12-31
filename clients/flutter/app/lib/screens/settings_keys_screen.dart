// SPDX-License-Identifier: MPL-2.0
//
// Settings → Library → «Ключи и аккаунты» (DSN-054): the user's own keys and
// logins for the sources of posters and descriptions, together on one page.
// Everything works without them, so they do not stand between the settings
// everybody uses. A field is kept when it is left; there is no «Save».

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../services/secure_store.dart';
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

bool _isLocked(Object e) => e is SecureStoreException;
void _locked(Object _) {}

/// What is typed stays; an empty field shows what is kept.
void _fill(TextEditingController field, String? kept) {
  if (field.text.isEmpty && (kept ?? '').isNotEmpty) field.text = kept!;
}

String _typedOr(String typed, String? kept) =>
    typed.isEmpty ? kept ?? '' : typed;

/// A key of TMDB is 32 hexadecimal digits, a read access token a long JWT.
/// An empty field is right too: no key of one's own.
bool tmdbKeyLooksRight(String typed) {
  final key = typed.trim();
  return key.isEmpty ||
      RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(key) ||
      (key.startsWith('eyJ') && key.split('.').length == 3); // l10n-ignore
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

  /// The kept keys were not read (yet): an empty field does not mean there
  /// is none (BUG-259).
  bool _tmdbUnread = true, _extraUnread = true;

  /// What is kept cannot be a key of TMDB: said under the field, or the
  /// posters would be missing for no visible reason (BUG-480).
  bool _tmdbOdd = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services != null) return;
    _services = Services.read(context);
    unawaited(_readTmdb().catchError(_locked, test: _isLocked));
    unawaited(_readExtra().catchError(_locked, test: _isLocked));
  }

  Future<void> _readTmdb() async {
    final k = await _services!.tmdbKey();
    _tmdbUnread = false;
    if (!mounted) return;
    _fill(_tmdb, k);
    setState(() => _tmdbOdd = !tmdbKeyLooksRight(_tmdb.text));
  }

  Future<void> _readExtra() async {
    final k = await _services!.extraProviderKeys();
    _extraUnread = false;
    if (!mounted) return;
    _fill(_tvdb, k.tvdb);
    _fill(_tvdbPin, k.tvdbPin);
    _fill(_fanart, k.fanart);
  }

  @override
  void dispose() {
    _tmdb.dispose();
    _tvdb.dispose();
    _tvdbPin.dispose();
    _fanart.dispose();
    super.dispose();
  }

  /// The fields may be gone while the store answers: read before it.
  Future<bool> _keepTmdb() async {
    var tmdb = _tmdb.text;
    if (_tmdbUnread) {
      tmdb = _typedOr(tmdb, await _services!.tmdbKey());
      _tmdbUnread = false;
      if (mounted) _fill(_tmdb, tmdb);
    }
    if (mounted) setState(() => _tmdbOdd = !tmdbKeyLooksRight(tmdb));
    await _services!.setTmdbKey(tmdb);
    return true;
  }

  Future<bool> _keepExtra() async {
    var (tvdb, pin, fanart) = (_tvdb.text, _tvdbPin.text, _fanart.text);
    if (_extraUnread) {
      final k = await _services!.extraProviderKeys();
      _extraUnread = false;
      tvdb = _typedOr(tvdb, k.tvdb);
      pin = _typedOr(pin, k.tvdbPin);
      fanart = _typedOr(fanart, k.fanart);
      if (mounted) {
        _fill(_tvdb, tvdb);
        _fill(_tvdbPin, pin);
        _fill(_fanart, fanart);
      }
    }
    await _services!.setExtraProviderKeys(
      tvdb: tvdb,
      tvdbPin: pin,
      fanart: fanart,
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
          subtitle: '${l.settingsTmdbSubtitle} ${l.commonTmdbNotice}',
          children: [
            SettingsField(
              fieldKey: const ValueKey('settings-tmdb-key'),
              label: l.settingsTmdbKeyLabel,
              hint: _tmdbOdd ? l.settingsTmdbKeyOdd : l.settingsTmdbHint,
              controller: _tmdb,
              secret: true,
              onSave: _keepTmdb,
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

  /// As in [_ProviderKeysState]: empty fields do not mean no account.
  bool _unread = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services != null) return;
    _services = Services.read(context);
    unawaited(_read().catchError(_locked, test: _isLocked));
  }

  Future<void> _read() async {
    final a = await _services!.anidbAccount();
    _unread = false;
    if (!mounted) return;
    _fill(_user, a.user);
    _fill(_password, a.password);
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
    var (user, password) = (_user.text, _password.text);
    if (_unread) {
      final a = await _services!.anidbAccount();
      _unread = false;
      user = _typedOr(user, a.user);
      password = _typedOr(password, a.password);
      if (mounted) {
        _fill(_user, user);
        _fill(_password, password);
      }
    }
    final empty = user.trim().isEmpty && password.isEmpty;
    final whole = user.trim().isNotEmpty && password.isNotEmpty;
    await _services!.setAnidbAccount(user: user, password: password);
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
