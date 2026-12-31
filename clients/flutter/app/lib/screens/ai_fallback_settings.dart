// SPDX-License-Identifier: MPL-2.0
//
// META-020: «ИИ-помощник распознавания» in Settings → Metadata. Off by
// default. The user picks a local OpenAI-compatible model (llama.cpp,
// Ollama, LM Studio) or an API with their own key, and agrees separately
// that file names (with at most two folders, never the full path) go to
// that model. The model only picks among the candidates the search found;
// what it helps with is always marked «Проверьте».

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/k_waiting.dart';
import '../widgets/secret_storage_text.dart';
import '../widgets/settings_field.dart';
import '../widgets/settings_tiles.dart';

/// The mode, the endpoint, the model, the key and the consent of the LLM
/// fallback; saved together.
class AiFallbackSettingsForm extends StatefulWidget {
  const AiFallbackSettingsForm({super.key});

  @override
  State<AiFallbackSettingsForm> createState() => _AiFallbackSettingsFormState();
}

class _AiFallbackSettingsFormState extends State<AiFallbackSettingsForm> {
  final _endpoint = TextEditingController();
  final _model = TextEditingController();
  final _key = TextEditingController();
  AiFallbackMode _mode = AiFallbackMode.off;
  bool _shareNames = false;
  AppServices? _services;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services != null) return;
    // UI-076: on the first screen it may not be read yet; an empty form
    // saved then would erase it.
    final services = Services.of(context);
    if (!services.aiFallbackKnown) return;
    _services = services;
    final s = services.aiFallback.value;
    _mode = s.mode;
    _endpoint.text = s.endpoint;
    _model.text = s.model;
    _key.text = s.apiKey ?? '';
    _shareNames = s.shareNames;
  }

  @override
  void dispose() {
    _endpoint.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  String _modeLabel(AppLocalizations l, AiFallbackMode m) => switch (m) {
    AiFallbackMode.off => l.settingsAiModeOff,
    AiFallbackMode.local => l.settingsAiModeLocal,
    AiFallbackMode.ownKey => l.settingsAiModeOwnKey,
  };

  bool get _complete =>
      _mode == AiFallbackMode.off ||
      _endpoint.text.trim().isNotEmpty && _model.text.trim().isNotEmpty;

  /// Kept as soon as there is something to ask: an address and a model.
  /// Turned off is kept at once.
  Future<bool> _keep() async {
    if (!_complete) return false;
    await _services!.setAiFallback(
      AiFallbackSettings(
        mode: _mode,
        endpoint: _endpoint.text,
        model: _model.text,
        apiKey: _key.text,
        shareNames: _shareNames,
      ),
    );
    // BUG-259: a kept key the form could not show before.
    if (mounted) {
      final kept = _services!.aiFallback.value.apiKey ?? '';
      if (_key.text.isEmpty && kept.isNotEmpty) _key.text = kept;
      setState(() {});
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final on = _mode != AiFallbackMode.off;
    return SettingsSection(
      key: const ValueKey('settings-ai-fallback'),
      title: l.settingsAiTitle,
      subtitle: l.settingsAiHint,
      children: [
        if (_services == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: KWaiting(key: ValueKey('settings-ai-waits'), size: 24),
            ),
          )
        else
          SettingsChoiceTile<AiFallbackMode>(
            key: const ValueKey('settings-ai-mode'),
            icon: Icons.auto_awesome_outlined,
            title: l.settingsAiMode,
            value: _mode,
            options: AiFallbackMode.values,
            label: (m) => _modeLabel(l, m),
            onChanged: (m) {
              setState(() => _mode = m);
              unawaited(saveSecret(context, _keep));
            },
          ),
        if (on) ...[
          SettingsField(
            fieldKey: const ValueKey('settings-ai-endpoint'),
            label: l.settingsAiEndpointLabel,
            // «localhost» of a phone is the phone, not the computer.
            hint: _mode != AiFallbackMode.local
                ? l.settingsAiEndpointKeyHint
                : switch (defaultTargetPlatform) {
                    TargetPlatform.iOS ||
                    TargetPlatform.android => l.settingsAiEndpointPhoneHint,
                    _ => l.settingsAiEndpointLocalHint,
                  },
            controller: _endpoint,
            keyboardType: TextInputType.url,
            onSave: _keep,
          ),
          SettingsField(
            fieldKey: const ValueKey('settings-ai-model'),
            label: l.settingsAiModelLabel,
            hint: l.settingsAiModelHint,
            controller: _model,
            onSave: _keep,
          ),
          SettingsField(
            fieldKey: const ValueKey('settings-ai-key'),
            label: l.settingsAiKeyLabel,
            hint: l.settingsAiKeyHint,
            controller: _key,
            secret: true,
            onSave: _keep,
          ),
          SettingsSwitchTile(
            key: const ValueKey('settings-ai-share-names'),
            icon: Icons.drive_file_rename_outline,
            title: l.settingsAiShareNames,
            subtitle: l.settingsAiShareNamesSubtitle,
            value: _shareNames,
            onChanged: (v) {
              setState(() => _shareNames = v);
              unawaited(saveSecret(context, _keep));
            },
          ),
          // Without both nothing is asked: said here, not after a button.
          ListenableBuilder(
            listenable: Listenable.merge([_endpoint, _model]),
            builder: (context, _) => _complete
                ? const SizedBox.shrink()
                : SettingsNote(
                    l.settingsAiIncomplete,
                    key: const ValueKey('settings-ai-incomplete'),
                  ),
          ),
        ],
      ],
    );
  }
}
