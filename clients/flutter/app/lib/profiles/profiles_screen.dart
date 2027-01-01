// SPDX-License-Identifier: MPL-2.0
//
// Settings → Profiles (UI-015): the list of profiles and the editor with
// the parental controls of the core (LIB-012: rating limit and country,
// unrated video, artwork, folder white list) and of the app (the Streams
// section). Opened only with the parent PIN (profile_flows.ensureParent).

import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/source_browser.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart' show SourceTypeIcon, sourceTwinPlace;
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart';
import '../widgets/k_panel.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/named_field.dart';
import '../widgets/page_bar.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/unsaved_changes.dart';
import 'pin_pad.dart';
import 'profile_avatar.dart';
import 'profile_controller.dart';
import 'profile_flows.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';

/// Rating limits offered, as minimum viewer ages; null = no limit.
const kProfileAgeLimits = <int?>[null, 0, 6, 12, 16, 18];

/// Countries whose rating can win (ADR-0055 `certification_age`); '' = the
/// strictest known rating.
const kProfileRatingCountries = <String>[
  '',
  'US',
  'GB',
  'DE',
  'FR',
  'NL',
  'RU',
  'AU',
  'CA',
  'BR',
  'JP',
  'KR',
];

String _countryLabel(AppLocalizations l, String code) => switch (code) {
  '' => l.profilesRatingCountryStrictest,
  'US' => l.profilesRatingCountryUs,
  'GB' => l.profilesRatingCountryGb,
  'DE' => l.profilesRatingCountryDe,
  'FR' => l.profilesRatingCountryFr,
  'NL' => l.profilesRatingCountryNl,
  'RU' => l.profilesRatingCountryRu,
  'AU' => l.profilesRatingCountryAu,
  'CA' => l.profilesRatingCountryCa,
  'BR' => l.profilesRatingCountryBr,
  'JP' => l.profilesRatingCountryJp,
  'KR' => l.profilesRatingCountryKr,
  _ => code,
};

String _ageLabel(AppLocalizations l, int? age) =>
    age == null ? l.profilesRatingNone : l.profilesRatingUpTo(age);

/// "Kid · PIN" under a profile's name.
String profileSummary(
  AppLocalizations l,
  LibraryProfile p, {
  bool active = false,
  bool justWatch = false,
}) => [
  if (active) l.profilesActive,
  if (justWatch) l.profilesJustWatch,
  if (p.isKid) l.profilesKid,
  if (!p.isKid && ProfileController.isRestricted(p)) l.profilesRestricted,
  if (p.maxAge != null) _ageLabel(l, p.maxAge),
  if (p.hasPin) l.profilesHasPin,
].join(' · ');

class ProfilesScreen extends StatelessWidget {
  const ProfilesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final ctl = Services.of(context).profileControl;
    // DSN-030: the profiles as one group, like Settings v2; the two ways to
    // add one as capsules, the usual one white.
    return Scaffold(
      key: const ValueKey('profiles-screen'),
      appBar: kLargeTitleBar(context, l.profilesTitle),
      body: ListenableBuilder(
        listenable: ctl,
        builder: (context, _) => ListView(
          // BUG-756: an index makes a node around all the rows; cut at the edge as
          // they scroll, it holds them still for a screen reader on Windows.
          addSemanticIndexes: false,

          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            8,
            d.pageInsets.right,
            d.bottomOf(context) + 24,
          ),
          children: [
            Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(bottom: d.isTv ? 18 : 24),
                      child: FocusTraversalGroup(
                        child: KPanel(
                          borderRadius: BorderRadius.circular(d.panelRadius),
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final (i, p) in ctl.all.indexed)
                                SettingsTile(
                                  autofocus: d.isTv && i == 0,
                                  key: ValueKey('profiles-item-${p.id}'),
                                  icon: Icons.person_outline,
                                  leading: ProfileAvatar.of(p, size: 48),
                                  title: profileName(l, p),
                                  // Nothing to say: the name stands in the
                                  // middle of its row.
                                  subtitle: switch (profileSummary(
                                    l,
                                    p,
                                    active: p.id == ctl.active?.id,
                                    justWatch: ctl.justWatch(p),
                                  )) {
                                    '' => null,
                                    final s => s,
                                  },
                                  subtitleLines: 2,
                                  onTap: () => _open(
                                    context,
                                    ProfileEditorScreen(profile: p),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        KButton(
                          key: const ValueKey('profiles-add'),
                          primary: !d.isTv,
                          icon: Icons.person_add_alt_1_outlined,
                          label: l.profilesAdd,
                          onPressed: () =>
                              _open(context, const ProfileEditorScreen()),
                        ),
                        KButton(
                          key: const ValueKey('profiles-add-kid'),
                          icon: Icons.child_care_outlined,
                          label: l.profilesAddKid,
                          onPressed: () => _open(
                            context,
                            const ProfileEditorScreen(kid: true),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    // Of its own: a screen reader read it before the profiles.
                    Semantics(
                      container: true,
                      child: Text(
                        l.profilesNote,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: KColors.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static void _open(BuildContext context, Widget screen) => unawaited(
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen)),
  );
}

/// Creates ([profile] null) or edits a profile.
class ProfileEditorScreen extends StatefulWidget {
  const ProfileEditorScreen({super.key, this.profile, this.kid = false});

  final LibraryProfile? profile;

  /// A new profile starts as a kid profile with the safe defaults.
  final bool kid;

  @override
  State<ProfileEditorScreen> createState() => _ProfileEditorScreenState();
}

class _ProfileEditorScreenState extends State<ProfileEditorScreen> {
  late final _name = TextEditingController(text: widget.profile?.name ?? '');
  late ProfileSettings _settings =
      widget.profile?.settings ??
      (widget.kid
          ? const ProfileSettings.kid(name: '')
          : const ProfileSettings(name: ''));
  late AvatarRef _avatar = AvatarRef.parse(
    // BUG-630: a profile that never had a colour is shown with the first.
    widget.profile != null
        ? widget.profile!.avatar
        : (widget.kid ? 'icon:0:3' : 'color:1'),
  );
  final _nameFocus = FocusNode(debugLabel: 'profile-name');
  final _scroll = ScrollController();
  List<ProfileFolder> _folders = const [];
  bool? _hideTwitch;
  bool _justWatch = false;
  String? _newPin;
  bool _saving = false;
  bool _foldersLoaded = false;

  /// The folders of an existing profile were read: before that nothing is
  /// said about them.
  late bool _foldersKnown = widget.profile == null;

  ProfileController get _ctl => Services.read(context).profileControl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_foldersLoaded) return;
    _foldersLoaded = true;
    final p = widget.profile;
    if (p != null) {
      _hideTwitch = _ctl.hidesTwitch(p);
      _justWatch = _ctl.justWatch(p);
      unawaited(
        _ctl.folders(p.id).then((f) {
          if (!mounted) return;
          final untouched = listEquals(_values, _saved);
          setState(() {
            _folders = f;
            _foldersKnown = true;
          });
          if (untouched) _saved = _values;
        }),
      );
    }
    _saved = _values;
  }

  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _restricted =>
      _settings.isKid ||
      _settings.maxAge != null ||
      _settings.hideUnrated ||
      _settings.hideArtwork ||
      _settings.restrictFolders;

  /// Hidden by default for restricted profiles (owner decision).
  bool get _effectiveHideTwitch => _hideTwitch ?? _restricted;

  /// What «Save» writes, to tell whether anything was changed (BUG-336).
  /// The PIN of an existing profile is not here: it is saved at once.
  List<Object?> get _values => [
    _name.text.trim(),
    _avatar.ref,
    _settings.isKid,
    _settings.maxAge,
    _settings.ratingCountry,
    _settings.hideUnrated,
    _settings.hideArtwork,
    _settings.restrictFolders,
    ..._folders,
    _hideTwitch,
    _justWatch,
    _newPin,
  ];
  late List<Object?> _saved;

  void _set(ProfileSettings s) => setState(() => _settings = s);

  void _setKid(bool on) => _set(
    on
        ? ProfileSettings.kid(
            name: _settings.name,
            avatar: _settings.avatar,
            maxAge: _settings.maxAge ?? 12,
            ratingCountry: _settings.ratingCountry,
          )
        : _settings.copyWith(isKid: false),
  );

  Future<void> _setPin() async {
    final l = context.l10n;
    final p = widget.profile;
    final pin = await showNewPinDialog(context, title: l.profilesPinSetTitle);
    if (pin == null || !mounted) return;
    if (p == null) {
      setState(() => _newPin = pin);
      return;
    }
    try {
      await _ctl.setPin(p.id, pin);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) sayProfileError(context, e);
    }
  }

  Future<void> _removePin() async {
    final p = widget.profile;
    if (p == null) {
      setState(() => _newPin = null);
      return;
    }
    try {
      await _ctl.setPin(p.id, null);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) sayProfileError(context, e);
    }
  }

  bool get _hasPin {
    final p = widget.profile;
    if (p == null) return _newPin != null;
    return _ctl.all.where((e) => e.id == p.id).firstOrNull?.hasPin ?? p.hasPin;
  }

  Future<void> _addFolder() async {
    final f = await showKDialog<ProfileFolder>(
      context: context,
      builder: (_) => const _FolderPickerDialog(),
    );
    if (f == null || !mounted || _folders.contains(f)) return;
    setState(() => _folders = [..._folders, f]);
  }

  Widget? _twitchAvatarSwitch(BuildContext context) {
    final twitch = Services.of(context).twitch;
    final account = twitch.account;
    if (!_avatar.isTwitch && (account == null || _settings.isKid)) return null;
    final l = context.l10n;
    return SettingsSwitchTile(
      key: const ValueKey('profile-avatar-twitch-toggle'),
      icon: Icons.live_tv_outlined,
      title: l.profilesAvatarFromTwitch,
      subtitle: l.profilesAvatarFromTwitchSubtitle,
      value: _avatar.isTwitch,
      onChanged: (on) => setState(() {
        if (!on) {
          _avatar = _avatar.base;
        } else if (account != null) {
          _avatar = _avatar.withTwitch(
            account.userId,
            twitch.avatarOf(account.userId),
          );
        }
      }),
    );
  }

  /// BUG-188: the profile made on the first start has no name of its own and
  /// shows as «Main profile»; a PIN or a limit can be set without one.
  bool get _mayStayUnnamed => widget.profile?.name.trim().isEmpty ?? false;

  /// The message under the empty name field.
  String? _nameError;

  Future<void> _save() async {
    final l = context.l10n;
    final name = _name.text.trim();
    if (name.isEmpty && !_mayStayUnnamed) {
      setState(() => _nameError = l.profilesNameRequired);
      // The name is at the top, «Save» at the bottom of a long page: the
      // error must be seen (BUG-297).
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _nameFocus.requestFocus();
      return;
    }
    final s = _settings.copyWith(name: name, avatar: _avatar.ref);
    final id = widget.profile?.id;
    if (_ctl.needsParentPinFor(s, id: id) &&
        !await ensureParentPinExists(context)) {
      return;
    }
    if (!mounted) return;
    // UI-047: the mode is left with a parent PIN of another profile.
    if (_justWatch && _ctl.needsParentPinForJustWatch(id: id)) {
      final mayAsk = _ctl.active != null && _ctl.active!.id != id;
      if (mayAsk && !_ctl.hasParentPin) await ensureParentPinExists(context);
      if (!mounted) return;
      if (_ctl.needsParentPinForJustWatch(id: id)) {
        sayProfileError(
          context,
          const ProfileChangeException(ProfileChangeError.needsParentPin),
        );
        return;
      }
    }
    setState(() => _saving = true);
    try {
      if (id == null) {
        await _ctl.create(
          s,
          pin: _justWatch ? null : _newPin,
          folders: _folders,
          hideTwitch: _hideTwitch,
          justWatch: _justWatch,
        );
      } else {
        await _ctl.update(
          id,
          s,
          folders: _folders,
          hideTwitch: _hideTwitch,
          justWatch: _justWatch,
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) sayProfileError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final l = context.l10n;
    final p = widget.profile!;
    final ok = await confirmDestructive(
      context,
      title: l.profilesDeleteTitle(profileName(l, p)),
      message: l.profilesDeleteBody,
      confirmLabel: l.profilesDelete,
      confirmKey: const ValueKey('profile-delete-confirm'),
    );
    if (!ok || !mounted) return;
    try {
      await _ctl.delete(p.id);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) sayProfileError(context, e);
    }
  }

  static double _discSize(KDensity d) => d.isTv ? 120 : 136;

  Widget _nameField(AppLocalizations l) => NamedField(
    name: l.profilesName,
    controller: _name,
    child: TextField(
      textCapitalization: TextCapitalization.words,
      key: const ValueKey('profile-name'),
      controller: _name,
      focusNode: _nameFocus,
      maxLength: 40,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.headlineSmall,
      onChanged: (_) {
        if (_nameError != null) setState(() => _nameError = null);
      },
      decoration: InputDecoration(
        hintText: _mayStayUnnamed ? l.profilesDefaultName : l.profilesName,
        // The name stands in the middle, and what is wrong with it too.
        error: _nameError == null
            ? null
            : Center(
                heightFactor: 1,
                child: Text(
                  _nameError!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: KColors.statusProblem),
                ),
              ),
        // The name says how long it is; the limit is far away.
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 24,
          vertical: 14,
        ),
        border: _capsule(BorderSide.none),
        enabledBorder: _capsule(BorderSide.none),
        focusedBorder: _capsule(
          BorderSide(color: KColors.accentSoft, width: 2),
        ),
      ),
    ),
  );

  static OutlineInputBorder _capsule(BorderSide side) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(28),
    borderSide: side,
  );

  /// The rare limits: open from the start when one of them is on.
  late bool _allLimits =
      !_settings.isKid && (_settings.hideUnrated || _settings.hideArtwork);

  /// The limits that are on, in words, so that the closed row says enough.
  String _limitsSummary(AppLocalizations l) {
    final country = _settings.ratingCountry;
    final on = [
      if (country.isNotEmpty)
        '${l.profilesRatingCountry}: ${_countryLabel(l, country)}',
      if (_settings.hideUnrated) l.profilesHideUnrated,
      if (_settings.hideArtwork) l.profilesHideArtwork,
      if (_effectiveHideTwitch) l.profilesHideTwitch,
    ];
    return on.isEmpty ? l.profilesMoreLimitsNone : on.join(' · ');
  }

  /// Which folders the profile sees. Never folded away: a child's profile is
  /// made with this limit on, and without a folder its library is empty.
  List<Widget> _folderChoice(AppLocalizations l, bool fromRestricted) {
    final theme = Theme.of(context).textTheme;
    final none = _foldersKnown && _folders.isEmpty;
    return [
      SettingsSwitchTile(
        key: const ValueKey('profile-restrict-folders'),
        icon: Icons.folder_special_outlined,
        title: l.profilesRestrictFolders,
        subtitle: l.profilesRestrictFoldersSubtitle,
        value: _settings.restrictFolders,
        onChanged: (v) => _set(_settings.copyWith(restrictFolders: v)),
      ),
      if (_settings.restrictFolders) ...[
        for (final f in _folders)
          SettingsTile(
            key: ValueKey('profile-folder-${f.sourceId}-${f.relPath}'),
            icon: Icons.folder_outlined,
            title: _folderLabel(l, f),
            subtitle: switch (Services.read(context)
                .managedSource(f.sourceId)) {
              final s? => sourceTwinPlace(
                l,
                s,
                Services.read(context).managedSources,
              ),
              null => null,
            },
            trailing: KButton(
              key: ValueKey('profile-folder-remove-${f.sourceId}-${f.relPath}'),
              label: l.profilesFolderRemove,
              onPressed: () => setState(
                () => _folders = [
                  for (final e in _folders)
                    if (e != f) e,
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (none) ...[
                Row(
                  key: const ValueKey('profile-folders-none'),
                  children: [
                    Icon(
                      Icons.visibility_off_outlined,
                      size: 20,
                      color: KColors.statusWarning,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l.profilesFoldersEmpty,
                        style: theme.bodyMedium?.copyWith(
                          color: KColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              KButton(
                key: const ValueKey('profile-add-folder'),
                onPressed: _addFolder,
                icon: Icons.create_new_folder_outlined,
                label: l.profilesFolderAdd,
              ),
              if (fromRestricted) ...[
                const SizedBox(height: 10),
                Text(
                  l.profilesFoldersFromKid,
                  style: theme.bodySmall?.copyWith(
                    color: KColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ];
  }

  String _folderLabel(AppLocalizations l, ProfileFolder f) {
    final services = Services.read(context);
    final source =
        services.managedSource(f.sourceId)?.name ??
        services.sources.where((s) => s.id == f.sourceId).firstOrNull?.name ??
        f.sourceId;
    return f.relPath.isEmpty
        ? l.profilesFolderWholeSource(l.placeName(source))
        : '${l.placeName(source)} / ${f.relPath}';
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final p = widget.profile;
    final ctl = Services.of(context).profileControl;
    final isActive = p != null && p.id == ctl.active?.id;
    final canDelete = p != null && !isActive && ctl.all.length > 1;
    return UnsavedChangesScope(
      changes: _name,
      isDirty: () => !listEquals(_values, _saved),
      onSave: _save,
      child: Scaffold(
        key: const ValueKey('profile-editor'),
        appBar: AppBar(
          centerTitle: true,
          title: Text(
            p == null
                ? (widget.kid ? l.profilesAddKid : l.profilesAdd)
                : l.profilesEdit,
          ),
        ),
        body: ListView(
          // BUG-756: an index makes a node around all the rows; cut at the edge as
          // they scroll, it holds them still for a screen reader on Windows.
          addSemanticIndexes: false,

          controller: _scroll,
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            8,
            d.pageInsets.right,
            d.bottomOf(context) + 32,
          ),
          children: [
            Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // DSN-054: the person first, as large as on «Who is
                    // watching», lighting the page; then what makes them up.
                    ValueListenableBuilder(
                      valueListenable: _name,
                      builder: (context, v, _) => Column(
                        children: [
                          PersonLamp(
                            key: ValueKey('profile-lamp-${_avatar.color}'),
                            avatar: _avatar,
                            size: _discSize(d),
                            child: ProfileAvatar(
                              avatar: _avatar,
                              name: v.text,
                              size: _discSize(d),
                              kid: _settings.isKid,
                            ),
                          ),
                          const SizedBox(height: 22),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: _nameField(l),
                          ),
                          const SizedBox(height: 24),
                          AvatarPicker(
                            value: _avatar,
                            name: v.text,
                            onChanged: (a) => setState(() => _avatar = a),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 28),
                    // TWI-032: the Twitch avatar of the signed-in account
                    // instead of the colour or picture (they come back when
                    // it is off).
                    ?_twitchAvatarSwitch(context),
                    // One switch needs no heading that says its name twice.
                    Padding(
                      key: const ValueKey('profile-section-just-watch'),
                      padding: EdgeInsets.only(bottom: d.isTv ? 18 : 24),
                      child: KPanel(
                        borderRadius: BorderRadius.circular(
                          d.panelRadius * .75,
                        ),
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SettingsSwitchTile(
                              key: const ValueKey('profile-just-watch'),
                              icon: Icons.smart_display_outlined,
                              title: l.profilesJustWatch,
                              subtitle: l.profilesJustWatchSectionSubtitle,
                              value: _justWatch,
                              onChanged: (v) => setState(() => _justWatch = v),
                            ),
                            // How to leave it matters once it is on.
                            if (_justWatch)
                              Padding(
                                key: const ValueKey(
                                  'profile-just-watch-no-pin',
                                ),
                                padding: const EdgeInsets.fromLTRB(
                                  50,
                                  0,
                                  12,
                                  8,
                                ),
                                child: Text(
                                  l.profilesJustWatchNoPin,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: KColors.textSecondary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    // A "just watch" profile has no PIN of its own (UI-047).
                    if (!_justWatch)
                      SettingsSection(
                        key: const ValueKey('profile-section-pin'),
                        icon: Icons.pin_outlined,
                        title: l.profilesPinSection,
                        subtitle: l.profilesPinSectionSubtitle,
                        children: [
                          SettingsTile(
                            key: const ValueKey('profile-pin'),
                            icon: Icons.password,
                            title: _hasPin
                                ? l.profilesPinChange
                                : l.profilesPinSet,
                            onTap: _setPin,
                          ),
                          if (_hasPin)
                            SettingsTile(
                              key: const ValueKey('profile-pin-remove'),
                              icon: Icons.lock_open_outlined,
                              title: l.profilesPinRemove,
                              onTap: _removePin,
                              trailing: const SizedBox.shrink(),
                            ),
                        ],
                      ),
                    SettingsSection(
                      key: const ValueKey('profile-section-parental'),
                      icon: Icons.family_restroom,
                      title: l.profilesParentalTitle,
                      children: [
                        SettingsSwitchTile(
                          key: const ValueKey('profile-kid'),
                          icon: Icons.child_care_outlined,
                          title: l.profilesKidProfile,
                          subtitle: l.profilesKidProfileSubtitle,
                          value: _settings.isKid,
                          onChanged: _setKid,
                        ),
                        _AgeLevels(
                          value: _settings.maxAge,
                          onChanged: (a) =>
                              _set(_settings.copyWith(maxAge: () => a)),
                        ),
                        SettingsTile(
                          key: const ValueKey('profile-limits-more'),
                          icon: Icons.tune_rounded,
                          title: l.profilesMoreLimits,
                          subtitle: _limitsSummary(l),
                          subtitleLines: 3,
                          onTap: () => setState(() => _allLimits = !_allLimits),
                          trailing: AnimatedRotation(
                            turns: _allLimits ? .25 : 0,
                            duration: PaMotion.of(context).fast,
                            child: Icon(
                              Icons.chevron_right,
                              color: KColors.textTertiary,
                            ),
                          ),
                        ),
                        if (_allLimits) ...[
                          SettingsChoiceTile<String>(
                            key: const ValueKey('profile-country'),
                            icon: Icons.public,
                            title: l.profilesRatingCountry,
                            hint: l.profilesRatingCountrySubtitle,
                            value: _settings.ratingCountry,
                            options: kProfileRatingCountries,
                            label: (c) => _countryLabel(l, c),
                            onChanged: (c) =>
                                _set(_settings.copyWith(ratingCountry: c)),
                          ),
                          SettingsSwitchTile(
                            key: const ValueKey('profile-hide-unrated'),
                            icon: Icons.help_outline,
                            title: l.profilesHideUnrated,
                            subtitle: l.profilesHideUnratedSubtitle,
                            value: _settings.hideUnrated,
                            onChanged: (v) =>
                                _set(_settings.copyWith(hideUnrated: v)),
                          ),
                          SettingsSwitchTile(
                            key: const ValueKey('profile-hide-artwork'),
                            icon: Icons.hide_image_outlined,
                            title: l.profilesHideArtwork,
                            subtitle: l.profilesHideArtworkSubtitle,
                            value: _settings.hideArtwork,
                            onChanged: (v) =>
                                _set(_settings.copyWith(hideArtwork: v)),
                          ),
                          SettingsSwitchTile(
                            key: const ValueKey('profile-hide-twitch'),
                            icon: Icons.live_tv_outlined,
                            title: l.profilesHideTwitch,
                            subtitle: l.profilesHideTwitchSubtitle,
                            value: _effectiveHideTwitch,
                            onChanged: (v) => setState(() => _hideTwitch = v),
                          ),
                        ],
                        ..._folderChoice(l, ctl.restricted),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: d.isTv ? 20 : 12,
                      runSpacing: 12,
                      children: [
                        KButton(
                          key: const ValueKey('profile-save'),
                          lens: true,
                          icon: Icons.check_rounded,
                          label: l.commonSave,
                          onPressed: _saving ? null : _save,
                        ),
                        if (canDelete)
                          KButton(
                            key: const ValueKey('profile-delete'),
                            tall: true,
                            icon: Icons.delete_outline_rounded,
                            label: l.profilesDelete,
                            onPressed: _delete,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The age limit as steps, each one tap away, with what it means under them.
class _AgeLevels extends StatelessWidget {
  const _AgeLevels({required this.value, required this.onChanged});

  final int? value;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Padding(
      key: const ValueKey('profile-max-age'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.profilesRatingLimit, style: theme.textTheme.titleMedium),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, a) in kProfileAgeLimits.indexed)
                // The places to press of two lines overlap: without a key they
                // are read across the lines.
                Semantics(
                  sortKey: OrdinalSortKey(i.toDouble()),
                  child: FilterPill(
                    key: ValueKey('profile-max-age-$i'),
                    label: a == null
                        ? l.profilesRatingNone
                        : '$a+', // l10n-ignore
                    semanticLabel: _ageLabel(l, a),
                    selected: a == value,
                    onTap: () => onChanged(a),
                  ),
                ),
            ],
          ),
          // Without a limit nothing is hidden.
          if (value != null) ...[
            const SizedBox(height: 10),
            Text(
              l.profilesRatingLimitSubtitle,
              style: theme.textTheme.bodySmall?.copyWith(
                color: KColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Picks a source or a folder in it for the white list.
class _FolderPickerDialog extends StatefulWidget {
  const _FolderPickerDialog();

  @override
  State<_FolderPickerDialog> createState() => _FolderPickerDialogState();
}

class _FolderPickerDialogState extends State<_FolderPickerDialog> {
  ManagedSource? _source;
  String _dir = '';
  List<BrowseEntry>? _entries;
  Object? _error;
  late final SourceBrowser _browser;
  bool _init = false;

  /// The first row of every level: there the remote starts.
  FocusNode _first = FocusNode(debugLabel: 'profile-folder-first');

  void _startAtFirst() {
    if (!KDensity.of(context).isTv) return;
    // A node of its own for every level: the old one goes with its row.
    final old = _first;
    setState(() => _first = FocusNode(debugLabel: 'profile-folder-first'));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
      if (mounted && _first.context != null) _first.requestFocus();
    });
  }

  @override
  void dispose() {
    _first.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_init) return;
    _init = true;
    final s = Services.read(context);
    _browser = SourceBrowser.of(s.library, s.sourceManager);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _startAtFirst();
    });
  }

  Future<void> _open(ManagedSource source, String dir) async {
    setState(() {
      _source = source;
      _dir = dir;
      _entries = null;
      _error = null;
    });
    try {
      await for (final listing in _browser.listings(source, dir)) {
        if (!mounted || _source != source || _dir != dir) return;
        final folders = [
          for (final e in listing.entries)
            if (e.isFolder && !isHiddenName(e.name)) e,
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        final first = _entries == null;
        setState(() {
          _entries = folders;
          // Out of reach is not «no folders inside».
          _error = folders.isEmpty ? listing.liveError : null;
        });
        // A fresher listing of the same folder leaves the remote alone.
        if (first) _startAtFirst();
      }
    } catch (e) {
      if (mounted && _source == source && _dir == dir) {
        setState(() => _error = e);
      }
    }
  }

  void _up() {
    final source = _source;
    if (source == null) return;
    if (_dir.isEmpty) {
      setState(() => _source = null);
      _startAtFirst();
      return;
    }
    final i = _dir.lastIndexOf('/');
    unawaited(_open(source, i < 0 ? '' : _dir.substring(0, i)));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final services = Services.of(context);
    final source = _source;
    final entries = _entries;
    Widget say(String text) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodyLarge
            ?.copyWith(color: KColors.textSecondary),
      ),
    );
    final List<Widget> rows;
    if (source == null) {
      rows = [
        // UI-076: on the first screen they may not be read yet.
        if (services.managedSources.isEmpty && !services.managedSourcesKnown)
          const SettingsWaiting(rows: 3)
        else if (services.managedSources.isEmpty)
          say(l.settingsNoSources),
        for (final (i, s) in services.managedSources.indexed)
          SettingsTile(
            key: ValueKey('profile-folder-source-${s.id}'),
            focusNode: i == 0 ? _first : null,
            icon: Icons.storage_outlined,
            leading: SourceTypeIcon(
              s.type,
              size: 24,
              color: KColors.textSecondary,
            ),
            title: l.placeName(s.name),
            subtitle: sourceTwinPlace(l, s, services.managedSources),
            onTap: () => _open(s, ''),
          ),
      ];
    } else {
      rows = [
        SettingsTile(
          key: const ValueKey('profile-folder-up'),
          focusNode: entries?.isEmpty ?? true ? _first : null,
          icon: Icons.arrow_upward_rounded,
          title: l.profilesFolderUp,
          onTap: _up,
          trailing: const SizedBox.shrink(),
        ),
        if (_error != null)
          say(l.profilesFolderListFailed)
        else if (entries == null)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(
              child: SizedBox.square(
                dimension: 36,
                child: PaMoonRing(busy: true),
              ),
            ),
          )
        else
          for (final (i, e) in entries.indexed)
            SettingsTile(
              key: ValueKey('profile-folder-entry-${e.relPath}'),
              focusNode: i == 0 ? _first : null,
              icon: Icons.folder_outlined,
              title: e.name,
              onTap: () => _open(source, e.relPath),
            ),
      ];
    }
    return KWindow(
      key: const ValueKey('profile-folder-picker'),
      maxWidth: 520,
      title: source == null
          ? l.profilesFolderAdd
          : (_dir.isEmpty ? l.placeName(source.name) : _dir.split('/').last),
      // Where this folder lies.
      message: source == null || _dir.isEmpty
          ? null
          : '${l.placeName(source.name)} / $_dir',
      actions: [
        KButton(label: l.commonCancel, onPressed: () => Navigator.pop(context)),
        if (source != null)
          KButton(
            key: const ValueKey('profile-folder-choose'),
            primary: !d.isTv,
            label: l.profilesFolderChoose,
            onPressed: () => Navigator.pop(
              context,
              ProfileFolder(sourceId: source.id, relPath: _dir),
            ),
          ),
      ],
      child: SizedBox(
        height: (MediaQuery.sizeOf(context).height * .42).clamp(180.0, 360.0),
        // Every level is read from its top.
        child: ListView(
          key: ValueKey((source?.id, _dir)),
          padding: EdgeInsets.zero,
          children: rows,
        ),
      ),
    );
  }
}
