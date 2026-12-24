// SPDX-License-Identifier: MPL-2.0
//
// META-041: titles translated for the search in Settings → Metadata — the
// switch (on by default) with the size of a download, what the models take
// on the device and a button that deletes them.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';
import 'detail_sections.dart' show formatSize;

class TitleTranslationSettings extends StatefulWidget {
  const TitleTranslationSettings({super.key});

  @override
  State<TitleTranslationSettings> createState() =>
      _TitleTranslationSettingsState();
}

class _TitleTranslationSettingsState extends State<TitleTranslationSettings> {
  TitleModels? _models;

  LibraryTitleTranslation? get _library =>
      switch (Services.read(context).library) {
        final LibraryTitleTranslation t => t,
        _ => null,
      };

  late final AppServices _services = Services.read(context);
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _busy = _recognising;
    _services.addListener(_onWork);
    _services.recognitionStatus.addListener(_onWork);
    unawaited(_read());
  }

  @override
  void dispose() {
    _services.removeListener(_onWork);
    _services.recognitionStatus.removeListener(_onWork);
    super.dispose();
  }

  bool get _recognising =>
      _services.scanning ||
      (_services.recognitionStatus.value?.running ?? false);

  /// A scan or an automatic run downloads the models: what they take is read
  /// again when it ends (BUG-280).
  void _onWork() {
    final busy = _recognising;
    if (_busy && !busy) unawaited(_read());
    _busy = busy;
  }

  Future<void> _read() async {
    try {
      final models = await _library?.titleModels();
      if (mounted) setState(() => _models = models);
    } catch (e) {
      debugPrint('Translation models unavailable: $e');
    }
  }

  Future<void> _delete() async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    String text;
    try {
      await _library?.deleteTitleModels();
      text = l.settingsTitleModelsDeleted;
    } catch (e) {
      debugPrint('Translation models not deleted: $e');
      text = l.settingsTitleModelsNotDeleted;
    }
    messenger?.showSnackBar(SnackBar(content: Text(text)));
    await _read();
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    final models = _models;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.titleTranslation,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-title-translation'),
            icon: Icons.manage_search,
            title: l.settingsTitleTranslation,
            subtitle: models == null
                ? l.settingsTitleTranslationSubtitle
                : l.settingsTitleTranslationSubtitleSize(
                    formatSize(l, locale, models.downloadBytes),
                  ),
            value: on,
            onChanged: services.setTitleTranslation,
          ),
        ),
        if (models != null && models.bytes > 0)
          SettingsTile(
            key: const ValueKey('settings-title-models-delete'),
            icon: Icons.delete_outline,
            title: l.settingsTitleModelsDelete,
            subtitle: l.settingsTitleModelsSize(
              formatSize(l, locale, models.bytes),
            ),
            trailing: const SizedBox.shrink(),
            onTap: _delete,
          ),
      ],
    );
  }
}
