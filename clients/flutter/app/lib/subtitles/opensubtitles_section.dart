// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart'
    show
        LibraryOnlineSubtitles,
        OnlineSubtitleError,
        OpenSubtitlesAccount,
        OpenSubtitlesStatus;

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_field.dart';
import '../widgets/settings_page.dart';
import '../widgets/k_waiting.dart';
import '../widgets/settings_tiles.dart';
import 'online_subtitles.dart';
import '../theme/kinolune_theme.dart';

/// «Субтитры из интернета» (PLAY-008): the OpenSubtitles login and
/// password (for the account's download limit) and an optional own API
/// key, kept in the device's secure storage. «Сохранить и проверить»
/// signs in and shows the downloads left today. While the build has no
/// Subdl key (PLAY-016), an optional field takes the user's own one.
class OpenSubtitlesSection extends StatefulWidget {
  const OpenSubtitlesSection({super.key});

  @override
  State<OpenSubtitlesSection> createState() => _OpenSubtitlesSectionState();
}

class _OpenSubtitlesSectionState extends State<OpenSubtitlesSection> {
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _key = TextEditingController();
  final _subdlKey = TextEditingController();
  AppServices? _services;
  bool _checking = false;
  String? _status;
  bool _statusBad = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services != null) return;
    final services = _services = Services.read(context);
    readOpenSubtitlesAccount(services.secureStore).then((a) {
      if (!mounted) return;
      setState(() {
        _login.text = a.username ?? '';
        _password.text = a.password ?? '';
        _key.text = a.apiKey ?? '';
        _subdlKey.text = a.subdlApiKey ?? '';
      });
    });
  }

  @override
  void dispose() {
    _login.dispose();
    _password.dispose();
    _key.dispose();
    _subdlKey.dispose();
    super.dispose();
  }

  OpenSubtitlesAccount get _account => OpenSubtitlesAccount(
    username: _login.text,
    password: _password.text,
    apiKey: _key.text,
    subdlApiKey: _subdlKey.text,
  );

  Future<bool> _keep() async {
    await writeOpenSubtitlesAccount(_services!.secureStore, _account);
    return true;
  }

  Future<void> _saveAndCheck() async {
    final services = Services.read(context);
    final l = context.l10n;
    final account = _account;
    setState(() {
      _checking = true;
      _status = null;
    });
    await writeOpenSubtitlesAccount(services.secureStore, account);
    final library = services.library;
    String status = l.subtitlesOnlineSaved;
    var bad = false;
    if (library is LibraryOnlineSubtitles && account.hasLogin) {
      try {
        final s = await (library as LibraryOnlineSubtitles).openSubtitlesStatus(
          account,
        );
        (status, bad) = _describe(l, s);
      } catch (_) {
        (status, bad) = (l.subtitlesOnlineErrorOther, true);
      }
    } else if (!account.hasLogin) {
      status = l.subtitlesOnlineNoAccount;
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _status = status;
      _statusBad = bad;
    });
  }

  static (String, bool) _describe(AppLocalizations l, OpenSubtitlesStatus s) {
    final error = s.error;
    if (error != null) {
      return (
        switch (error) {
          OnlineSubtitleError.login => l.subtitlesOnlineErrorLogin,
          OnlineSubtitleError.keyRejected => l.subtitlesOnlineErrorKey,
          OnlineSubtitleError.noKey => l.subtitlesOnlineErrorNoKey,
          OnlineSubtitleError.network => l.subtitlesOnlineErrorNetwork,
          _ => l.subtitlesOnlineErrorOther,
        },
        true,
      );
    }
    final q = s.quota;
    if (q?.remaining != null && q?.allowed != null) {
      final left = q!.remaining! < 0 ? 0 : q.remaining!;
      return (l.subtitlesOnlineQuota(left, q.allowed!), false);
    }
    return (l.subtitlesOnlineSignedIn, false);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final library = Services.of(context).library;
    final hasProjectKey =
        library is LibraryOnlineSubtitles &&
        (library as LibraryOnlineSubtitles).openSubtitlesHasProjectKey;
    final subdlHasKey =
        library is LibraryOnlineSubtitles &&
        (library as LibraryOnlineSubtitles).subdlHasProjectKey;
    return SettingsSection(
      key: const ValueKey('settings-section-opensubtitles'),
      icon: Icons.travel_explore_outlined,
      title: l.subtitlesOnlineTitle,
      subtitle: l.subtitlesOnlineSubtitle,
      children: [
        SettingsField(
          fieldKey: const ValueKey('opensubtitles-login'),
          label: l.subtitlesOnlineLogin,
          controller: _login,
          onSave: _keep,
        ),
        SettingsField(
          fieldKey: const ValueKey('opensubtitles-password'),
          label: l.subtitlesOnlinePassword,
          hint: l.subtitlesOnlineAccountHint,
          controller: _password,
          secret: true,
          onSave: _keep,
        ),
        SettingsField(
          fieldKey: const ValueKey('opensubtitles-key'),
          label: hasProjectKey
              ? l.subtitlesOnlineApiKey
              : l.subtitlesOnlineApiKeyRequired,
          hint: hasProjectKey
              ? l.subtitlesOnlineKeyHint
              : l.subtitlesOnlineNoKeyHint,
          controller: _key,
          secret: true,
          onSave: _keep,
        ),
        if (!subdlHasKey)
          SettingsField(
            fieldKey: const ValueKey('subdl-key'),
            label: l.subtitlesOnlineSubdlKey,
            hint: l.subtitlesOnlineSubdlKeyHint,
            controller: _subdlKey,
            secret: true,
            onSave: _keep,
          ),
        SettingsExtra(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Wrap(
              spacing: 14,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                KButton(
                  key: const ValueKey('opensubtitles-save'),
                  label: l.subtitlesOnlineCheck,
                  icon: Icons.login_rounded,
                  onPressed: _checking ? null : _saveAndCheck,
                ),
                if (_checking)
                  const KWaiting()
                else if (_status case final status?)
                  Text(
                    status,
                    key: const ValueKey('opensubtitles-status'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: _statusBad ? KColors.statusWarning : null,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// «Субтитры из интернета» on a page of its own (DSN-054): Playback and the
/// style of the subtitles lead here.
class OnlineSubtitlesScreen extends StatelessWidget {
  const OnlineSubtitlesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final title = context.l10n.subtitlesOnlineTitle;
    return SettingsPage(
      icon: Icons.travel_explore_outlined,
      title: title,
      // A field in focus opens the keyboard of a TV by itself.
      focusFirst: false,
      children: [
        SettingsPageTitle(title: title, child: const OpenSubtitlesSection()),
      ],
    );
  }
}
