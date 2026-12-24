// SPDX-License-Identifier: MPL-2.0
//
// META-020: «ИИ-помощник распознавания» in Settings → Metadata. Off by
// default. The user picks a local OpenAI-compatible model (llama.cpp,
// Ollama, LM Studio) or an API with their own key, and agrees separately
// that file names (with at most two folders, never the full path) go to
// that model. The model only picks among the candidates the search found;
// what it helps with is always marked «Проверьте».

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/focusable.dart';
import '../widgets/secret_storage_text.dart';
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
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    // UI-076: on the first screen it may not be read yet; an empty form
    // saved then would erase it.
    final services = Services.of(context);
    if (!services.aiFallbackKnown) return;
    _loaded = true;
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

  Future<void> _save() async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final on = _mode != AiFallbackMode.off;
    if (on && (_endpoint.text.trim().isEmpty || _model.text.trim().isEmpty)) {
      messenger?.showSnackBar(SnackBar(content: Text(l.settingsAiIncomplete)));
      return;
    }
    final services = Services.read(context);
    final saved = await saveSecret(
      context,
      () => services.setAiFallback(
        AiFallbackSettings(
          mode: _mode,
          endpoint: _endpoint.text,
          model: _model.text,
          apiKey: _key.text,
          shareNames: _shareNames,
        ),
      ),
    );
    if (!mounted || !saved) return;
    // BUG-259: a kept key the form could not show before.
    _key.text = services.aiFallback.value.apiKey ?? '';
    messenger?.showSnackBar(SnackBar(content: Text(l.settingsAiSaved)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    final on = _mode != AiFallbackMode.off;
    Widget field(
      TextEditingController c,
      String label,
      String hint,
      Key key, {
      bool secret = false,
    }) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: TextField(
        key: key,
        controller: c,
        obscureText: secret,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: label,
          helperText: hint,
          helperMaxLines: 4,
        ),
        maxLines: 1,
      ),
    );
    return Padding(
      key: const ValueKey('settings-ai-fallback'),
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.settingsAiTitle, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(l.settingsAiHint, style: theme.textTheme.labelSmall),
          if (!_loaded)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(
                child: CircularProgressIndicator(
                  key: ValueKey('settings-ai-waits'),
                ),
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
              onChanged: (m) => setState(() => _mode = m),
            ),
          if (on) ...[
            field(
              _endpoint,
              l.settingsAiEndpointLabel,
              _mode == AiFallbackMode.local
                  ? l.settingsAiEndpointLocalHint
                  : l.settingsAiEndpointKeyHint,
              const ValueKey('settings-ai-endpoint'),
            ),
            field(
              _model,
              l.settingsAiModelLabel,
              l.settingsAiModelHint,
              const ValueKey('settings-ai-model'),
            ),
            field(
              _key,
              l.settingsAiKeyLabel,
              l.settingsAiKeyHint,
              const ValueKey('settings-ai-key'),
              secret: true,
            ),
            SettingsSwitchTile(
              key: const ValueKey('settings-ai-share-names'),
              icon: Icons.drive_file_rename_outline,
              title: l.settingsAiShareNames,
              subtitle: l.settingsAiShareNamesSubtitle,
              value: _shareNames,
              onChanged: (v) => setState(() => _shareNames = v),
            ),
          ],
          if (_loaded) ...[
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('settings-ai-save'),
                label: l.commonSave,
                onPressed: _save,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
