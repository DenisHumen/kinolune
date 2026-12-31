// SPDX-License-Identifier: MPL-2.0
//
// Settings of MUS-015: the music equalizer (a tile in «Музыка» and its
// page) and the scrobbling section (Last.fm, ListenBrainz).

import 'dart:async';

import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show Equalizer, EqualizerPreset;

import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../services/external_links.dart';
import '../../services/secure_store.dart';
import '../../widgets/focusable.dart';
import '../../widgets/glass_pill.dart';
import '../../widgets/k_window.dart';
import '../../widgets/secret_storage_text.dart';
import '../../widgets/settings_page.dart';
import '../../widgets/settings_tiles.dart';
import 'scrobbling.dart';
import '../../widgets/k_overlays.dart';

/// The name of [p] in the UI language.
String equalizerPresetName(AppLocalizations l, EqualizerPreset p) =>
    switch (p) {
      EqualizerPreset.flat => l.eqPresetFlat,
      EqualizerPreset.bassBoost => l.eqPresetBassBoost,
      EqualizerPreset.trebleBoost => l.eqPresetTrebleBoost,
      EqualizerPreset.vocal => l.eqPresetVocal,
      EqualizerPreset.rock => l.eqPresetRock,
      EqualizerPreset.pop => l.eqPresetPop,
      EqualizerPreset.jazz => l.eqPresetJazz,
      EqualizerPreset.classical => l.eqPresetClassical,
      EqualizerPreset.electronic => l.eqPresetElectronic,
      EqualizerPreset.loudness => l.eqPresetLoudness,
      EqualizerPreset.custom => l.eqPresetCustom,
    };

String _band(AppLocalizations l, int hz) =>
    hz >= 1000 ? l.eqBandKhz('${hz ~/ 1000}') : l.eqBandHz('$hz');

/// «+6,0 дБ», «−4,0 дБ», in the numbers of the language (BUG-618).
String decibelsLabel(AppLocalizations l, double v) => l.eqDecibels(
  '${v > 0
      ? '+'
      : v < 0
      ? '−'
      : ''}${NumberFormat('0.0', l.localeName).format(v.abs())}',
);

/// «Эквалайзер» in the music settings: on/off and the preset; opens
/// [EqualizerScreen].
class EqualizerTile extends StatelessWidget {
  const EqualizerTile({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final eq = services.music.audioProfile.equalizer;
    return SettingsTile(
      key: const ValueKey('settings-music-equalizer'),
      icon: Icons.graphic_eq,
      title: l.eqTitle,
      value: eq.enabled ? equalizerPresetName(l, eq.preset) : l.eqOff,
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const EqualizerScreen())),
    );
  }
}

/// The 10-band equalizer of the active profile.
class EqualizerScreen extends StatelessWidget {
  const EqualizerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final eq = services.music.audioProfile.equalizer;
    void set(Equalizer e) => unawaited(services.setMusicEqualizer(e));
    return SettingsPage(
      scrollKey: const ValueKey('equalizer-page'),
      icon: Icons.graphic_eq,
      title: l.eqTitle,
      children: [
        SettingsSection(
          title: l.eqTitle,
          subtitle: l.eqBitPerfectNote,
          children: [
            SettingsSwitchTile(
              key: const ValueKey('eq-enabled'),
              icon: Icons.graphic_eq,
              title: l.eqEnabled,
              value: eq.enabled,
              onChanged: (v) => set(eq.copyWith(enabled: v)),
            ),
            if (eq.enabled)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
                child: FocusTraversalGroup(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final p in EqualizerPreset.values)
                        if (p != EqualizerPreset.custom || eq.preset == p)
                          FilterPill(
                            key: ValueKey('eq-preset-${p.name}'),
                            label: equalizerPresetName(l, p),
                            selected: eq.preset == p,
                            onTap: () => set(eq.withPreset(p)),
                          ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        // Off, there is nothing to set.
        if (eq.enabled)
          SettingsRows(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _GainRow(
                  key: const ValueKey('eq-preamp'),
                  label: l.eqPreamp,
                  value: eq.preampDb,
                  onChanged: (v) => set(eq.copyWith(preampDb: v)),
                ),
                for (var i = 0; i < Equalizer.bands.length; i++)
                  _GainRow(
                    key: ValueKey('eq-band-$i'),
                    label: _band(l, Equalizer.bands[i]),
                    value: i < eq.gainsDb.length ? eq.gainsDb[i] : 0,
                    onChanged: (v) => set(eq.withBand(i, v)),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A band in steps of half a decibel.
class _GainRow extends StatelessWidget {
  const _GainRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final double value;
  final ValueChanged<double> onChanged;

  static const _step = .5;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final v = value.clamp(Equalizer.minGainDb, Equalizer.maxGainDb).toDouble();
    double at(double step) => Equalizer.minGainDb + step * _step;
    return SettingsSliderTile(
      title: label,
      value: decibelsLabel(l, v),
      position: (v - Equalizer.minGainDb) / _step,
      steps: ((Equalizer.maxGainDb - Equalizer.minGainDb) / _step).round(),
      say: (step) => decibelsLabel(l, at(step)),
      onChanged: (step) => onChanged(at(step)),
    );
  }
}

class ScrobbleSettingsSection extends StatelessWidget {
  const ScrobbleSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final s = services.scrobbling;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final a = s.accounts;
        final st = s.status;
        // UI-076: not «not connected» before the saved accounts are read.
        final waits = s.waits;
        String pending(int n) => n > 0 ? ' · ${l.scrobblePending(n)}' : '';
        return SettingsSection(
          key: const ValueKey('settings-section-scrobble'),
          icon: Icons.podcasts_outlined,
          title: l.scrobbleTitle,
          subtitle: !s.available
              ? l.scrobbleUnavailable
              : s.offersLastfm
              ? l.scrobbleSubtitle
              : l.scrobbleSubtitleListenbrainz,
          children: [
            if (s.available && s.offersLastfm) ...[
              SettingsTile(
                key: const ValueKey('scrobble-lastfm'),
                icon: Icons.radio_outlined,
                title: 'Last.fm', // l10n-ignore
                subtitle: waits
                    ? '…' // l10n-ignore
                    : st.lastfmNeedsAuth && a.lastfmConnected
                    ? l.scrobbleReconnect
                    : a.lastfmConnected
                    ? l.scrobbleConnectedAs(a.lastfmName ?? '') +
                          pending(st.lastfmPending)
                    : l.scrobbleNotConnected,
                trailing: KButton(
                  label: a.lastfmConnected && !st.lastfmNeedsAuth
                      ? l.scrobbleDisconnect
                      : l.scrobbleConnect,
                  onPressed: waits
                      ? null
                      : () => a.lastfmConnected && !st.lastfmNeedsAuth
                            ? unawaited(saveSecret(context, s.disconnectLastfm))
                            : unawaited(_connectLastfm(context, s)),
                ),
              ),
              SettingsTile(
                key: const ValueKey('scrobble-lastfm-key'),
                icon: Icons.key_outlined,
                title: s.needsOwnLastfmKey
                    ? l.scrobbleLastfmKey
                    : l.scrobbleLastfmKeyOptional,
                subtitle: a.lastfmApiKey == null
                    ? l.scrobbleLastfmKeyHint
                    : l.scrobbleLastfmKeySet,
                subtitleLines: 2,
                onTap: waits
                    ? null
                    : () => unawaited(_editLastfmKey(context, s)),
              ),
            ],
            if (s.available) ...[
              SettingsTile(
                key: const ValueKey('scrobble-listenbrainz'),
                icon: Icons.headphones_outlined,
                title: 'ListenBrainz', // l10n-ignore
                subtitle: st.listenbrainzNeedsAuth && a.listenbrainzConnected
                    ? l.scrobbleReconnect
                    : a.listenbrainzConnected
                    ? l.scrobbleConnectedAs(a.listenbrainzUser ?? '') +
                          pending(st.listenbrainzPending)
                    // How to connect is said in its window.
                    : null,
                subtitleLines: 2,
                trailing: KButton(
                  label: a.listenbrainzConnected && !st.listenbrainzNeedsAuth
                      ? l.scrobbleDisconnect
                      : l.scrobbleConnect,
                  onPressed: waits
                      ? null
                      : () =>
                            a.listenbrainzConnected && !st.listenbrainzNeedsAuth
                            ? unawaited(
                                saveSecret(context, s.disconnectListenbrainz),
                              )
                            : unawaited(_connectListenbrainz(context, s)),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

String _error(AppLocalizations l, Object e) => switch (e) {
  ScrobbleException(code: 'no_key') => l.scrobbleErrorNoKey,
  ScrobbleException(code: 'refused') => l.scrobbleErrorRefused,
  SecureStoreException() => l.secretsNotSaved,
  _ => l.scrobbleErrorUnavailable,
};

void _snack(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));

/// Desktop sign-in: the browser page, then «Готово» here.
Future<void> _connectLastfm(
  BuildContext context,
  MusicScrobbleController s,
) async {
  final l = context.l10n;
  if (s.needsOwnLastfmKey && s.accounts.lastfmApiKey == null) {
    _snack(context, l.scrobbleErrorNoKey);
    return _editLastfmKey(context, s);
  }
  LastFmAuthStart start;
  try {
    start = await s.beginLastfm();
  } catch (e) {
    if (context.mounted) _snack(context, _error(l, e));
    return;
  }
  final opened = await openExternalLink(Uri.parse(start.url));
  if (!context.mounted) return;
  final done = await showKDialog<bool>(
    context: context,
    builder: (context) => KWindow(
      title: 'Last.fm', // l10n-ignore
      message: opened
          ? l.scrobbleLastfmAllow
          : l.scrobbleLastfmOpenManually(start.url),
      actions: [
        KButton(
          label: l.commonCancel,
          onPressed: () => Navigator.pop(context, false),
        ),
        KButton(
          key: const ValueKey('scrobble-lastfm-done'),
          label: l.scrobbleLastfmDone,
          primary: true,
          autofocus: true,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
      child: opened ? null : SelectableText(start.url),
    ),
  );
  if (done != true) return;
  try {
    await s.finishLastfm(start.token);
    if (context.mounted) {
      _snack(context, l.scrobbleConnectedAs(s.accounts.lastfmName ?? ''));
    }
  } catch (e) {
    if (context.mounted) _snack(context, _error(l, e));
  }
}

Future<void> _editLastfmKey(
  BuildContext context,
  MusicScrobbleController s,
) async {
  final l = context.l10n;
  final typed = await showKDialog<(String, String)>(
    context: context,
    builder: (context) => KDialogFields(
      initial: [s.accounts.lastfmApiKey, s.accounts.lastfmSecret],
      builder: (context, texts) {
        final [key, secret] = texts;
        return KWindow(
          title: l.scrobbleLastfmKey,
          message: l.scrobbleLastfmKeyHint,
          actions: [
            KButton(
              label: l.commonCancel,
              onPressed: () => Navigator.pop(context),
            ),
            KButton(
              label: l.commonSave,
              primary: true,
              onPressed: () => Navigator.pop(context, (key.text, secret.text)),
            ),
          ],
          child: Column(
            children: [
              TextField(
                autocorrect: false,
                key: const ValueKey('scrobble-lastfm-api-key'),
                controller: key,
                autofocus: true,
                decoration: InputDecoration(labelText: l.scrobbleLastfmApiKey),
              ),
              const SizedBox(height: 10),
              TextField(
                autocorrect: false,
                key: const ValueKey('scrobble-lastfm-secret'),
                controller: secret,
                obscureText: true,
                decoration: InputDecoration(labelText: l.scrobbleLastfmSecret),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (typed == null || !context.mounted) return;
  final (k, sec) = typed;
  try {
    await saveSecret(context, () => s.setLastfmKey(k, sec));
  } catch (e) {
    if (context.mounted) _snack(context, _error(l, e));
  }
}

Future<void> _connectListenbrainz(
  BuildContext context,
  MusicScrobbleController s,
) async {
  final l = context.l10n;
  final t = await showKDialog<String>(
    context: context,
    builder: (context) => KDialogFields(
      initial: const [null],
      builder: (context, texts) {
        final [token] = texts;
        return KWindow(
          title: 'ListenBrainz', // l10n-ignore
          message: l.scrobbleListenbrainzHint,
          actions: [
            KButton(
              label: l.commonCancel,
              onPressed: () => Navigator.pop(context),
            ),
            KButton(
              label: l.scrobbleConnect,
              primary: true,
              onPressed: () => Navigator.pop(context, token.text),
            ),
          ],
          child: TextField(
            key: const ValueKey('scrobble-listenbrainz-token'),
            controller: token,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(labelText: l.scrobbleListenbrainzToken),
          ),
        );
      },
    ),
  );
  if (t == null || t.trim().isEmpty) return;
  try {
    await s.connectListenbrainz(t);
    if (context.mounted) {
      _snack(context, l.scrobbleConnectedAs(s.accounts.listenbrainzUser ?? ''));
    }
  } catch (e) {
    if (context.mounted) _snack(context, _error(l, e));
  }
}
