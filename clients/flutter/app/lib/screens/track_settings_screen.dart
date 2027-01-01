// SPDX-License-Identifier: MPL-2.0

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_window.dart';
import '../widgets/settings_page.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/k_overlays.dart';

/// Languages and sound (PLAY-004, design 01 §1.4 "Language" and "Audio"),
/// per profile: the audio and subtitle languages the player picks (Auto,
/// Original, chosen languages), when subtitles come on, SDH, and the sound
/// processing — stereo downmix, its normalization, LFE in stereo and
/// Volume Boost. The OSD audio panel has quick toggles for the sound.
class TrackSettingsScreen extends StatelessWidget {
  const TrackSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        services.trackPolicy,
        services.audioProcessing,
      ]),
      builder: (context, _) {
        final p = services.trackPolicy.value;
        final a = services.audioProcessing.value;
        return SettingsPage(
          icon: Icons.translate,
          title: l.settingsLanguagesSound,
          children: [
            SettingsSection(
              key: const ValueKey('tracks-section-languages'),
              title: l.tracksSectionLanguages,
              children: _languages(context, services, p, l),
            ),
            SettingsSection(
              key: const ValueKey('tracks-section-sound'),
              title: l.tracksSectionSound,
              children: _sound(services, a, l),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _languages(
    BuildContext context,
    AppServices services,
    TrackPolicy p,
    AppLocalizations l,
  ) {
    String mode(LanguageMode m, {required bool audio}) => switch (m) {
      LanguageMode.auto => audio ? l.tracksModeAutoAudio : l.tracksModeAuto,
      LanguageMode.original => l.tracksModeOriginal,
      LanguageMode.custom => l.tracksModeCustom,
    };
    return [
      SettingsChoiceTile<LanguageMode>(
        key: const ValueKey('tracks-audio-mode'),
        icon: Icons.record_voice_over_outlined,
        title: l.tracksAudioLanguage,
        hint: l.tracksAudioHint,
        value: p.audio.mode,
        options: LanguageMode.values,
        label: (m) => mode(m, audio: true),
        onChanged: (m) => services.setTrackPolicy(
          p.copyWith(audio: p.audio.copyWith(mode: m)),
        ),
      ),
      if (p.audio.mode == LanguageMode.custom)
        SettingsTile(
          key: const ValueKey('tracks-audio-languages'),
          icon: Icons.format_list_numbered,
          title: l.tracksLanguagesTitle,
          value: _names(p.audio.languages, l),
          onTap: () async {
            final picked = await pickLanguages(context, p.audio.languages);
            if (picked == null) return;
            final now = services.trackPolicy.value;
            await services.setTrackPolicy(
              now.copyWith(audio: now.audio.copyWith(languages: picked)),
            );
          },
        ),
      SettingsChoiceTile<LanguageMode>(
        key: const ValueKey('tracks-subtitle-mode-lang'),
        icon: Icons.subtitles_outlined,
        title: l.tracksSubtitleLanguage,
        hint: l.tracksSubtitleHint,
        value: p.subtitles.mode,
        options: LanguageMode.values,
        label: (m) => mode(m, audio: false),
        onChanged: (m) => services.setTrackPolicy(
          p.copyWith(subtitles: p.subtitles.copyWith(mode: m)),
        ),
      ),
      if (p.subtitles.mode == LanguageMode.custom)
        SettingsTile(
          key: const ValueKey('tracks-subtitle-languages'),
          icon: Icons.format_list_numbered,
          title: l.tracksLanguagesTitle,
          value: _names(p.subtitles.languages, l),
          onTap: () async {
            final picked = await pickLanguages(context, p.subtitles.languages);
            if (picked == null) return;
            final now = services.trackPolicy.value;
            await services.setTrackPolicy(
              now.copyWith(
                subtitles: now.subtitles.copyWith(languages: picked),
              ),
            );
          },
        ),
      SettingsChoiceTile<SubtitleMode>(
        key: const ValueKey('tracks-subtitle-when'),
        icon: Icons.closed_caption_outlined,
        title: l.tracksSubtitleMode,
        hint: l.tracksSubtitleModeHint,
        value: p.subtitleMode,
        options: SubtitleMode.values,
        label: (m) => switch (m) {
          SubtitleMode.auto => l.tracksSubtitleModeAuto,
          SubtitleMode.always => l.tracksSubtitleModeAlways,
          SubtitleMode.forcedOnly => l.tracksSubtitleModeForced,
          SubtitleMode.off => l.tracksSubtitleModeOff,
        },
        onChanged: (m) => services.setTrackPolicy(p.copyWith(subtitleMode: m)),
      ),
      SettingsChoiceTile<SdhPreference>(
        key: const ValueKey('tracks-sdh'),
        icon: Icons.hearing_outlined,
        title: l.tracksSdh,
        value: p.sdh,
        options: SdhPreference.values,
        label: (m) => switch (m) {
          SdhPreference.auto => l.tracksSdhAuto,
          SdhPreference.prefer => l.tracksSdhPrefer,
          SdhPreference.avoid => l.tracksSdhAvoid,
        },
        onChanged: (m) => services.setTrackPolicy(p.copyWith(sdh: m)),
      ),
    ];
  }

  List<Widget> _sound(
    AppServices services,
    AudioProcessing a,
    AppLocalizations l,
  ) => [
    SettingsChoiceTile<DownmixMode>(
      key: const ValueKey('tracks-downmix'),
      icon: Icons.headphones_outlined,
      title: l.tracksDownmix,
      hint: l.tracksDownmixHint,
      value: a.downmix,
      options: DownmixMode.values,
      label: (m) => switch (m) {
        DownmixMode.auto => l.tracksDownmixAuto,
        DownmixMode.stereo => l.tracksDownmixStereo,
      },
      onChanged: (m) => services.setAudioProcessing(a.copyWith(downmix: m)),
    ),
    SettingsSwitchTile(
      key: const ValueKey('tracks-normalize'),
      icon: Icons.compress,
      title: l.tracksNormalize,
      subtitle: l.tracksNormalizeSubtitle,
      value: a.normalizeDownmix,
      onChanged: (v) =>
          services.setAudioProcessing(a.copyWith(normalizeDownmix: v)),
    ),
    SettingsSwitchTile(
      key: const ValueKey('tracks-lfe'),
      icon: Icons.speaker_outlined,
      title: l.tracksLfe,
      subtitle: l.tracksLfeSubtitle,
      value: a.lfeToStereo,
      onChanged: (v) => services.setAudioProcessing(a.copyWith(lfeToStereo: v)),
    ),
    SettingsChoiceTile<int>(
      key: const ValueKey('tracks-boost'),
      icon: Icons.volume_up_outlined,
      title: l.tracksBoost,
      hint: l.tracksBoostHint,
      value: a.clampedBoost,
      options: AudioProcessing.boostSteps,
      label: (v) => v == 100 ? l.tracksBoostOff : l.tracksBoostValue(v),
      onChanged: (v) => services.setAudioProcessing(a.copyWith(boost: v)),
    ),
  ];

  static String _names(List<String> codes, AppLocalizations l) => codes.isEmpty
      ? l.tracksLanguagesNone
      : codes.map(languageName).join(', ');
}

/// Languages offered in the list (ISO 639-2/B) with their own names: a
/// name in its own language needs no translation.
final List<(String, String)> kTrackLanguages = [
  for (final c in const [
    'rus',
    'eng',
    'ukr',
    'bel',
    'kaz',
    'ger',
    'fre',
    'spa',
    'ita',
    'por',
    'pol',
    'cze',
    'dut',
    'swe',
    'nor',
    'dan',
    'fin',
    'tur',
    'jpn',
    'kor',
    'chi',
    'ara',
    'heb',
    'hin',
  ])
    (c, ownLanguageName(c)),
];

/// The own name of [code] (any form [normalizeLanguage] reads), else the
/// code itself.
String languageName(String code) => ownLanguageName(code);

/// Asks for an ordered list of languages: tapping a language adds it at
/// the end or removes it. Null if cancelled.
Future<List<String>?> pickLanguages(
  BuildContext context,
  List<String> current,
) => showKDialog<List<String>>(
  context: context,
  builder: (context) => _LanguagesDialog(initial: current),
);

class _LanguagesDialog extends StatefulWidget {
  const _LanguagesDialog({required this.initial});

  final List<String> initial;

  @override
  State<_LanguagesDialog> createState() => _LanguagesDialogState();
}

class _LanguagesDialogState extends State<_LanguagesDialog> {
  static const _fade = 28.0;

  final _done = FocusNode(debugLabel: 'tracks-languages-done');

  @override
  void dispose() {
    _done.dispose();
    super.dispose();
  }

  /// BUG-697: below the list «Done» was thirty languages away for a remote.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowRight ||
        !KDensity.of(context).isTv) {
      return KeyEventResult.ignored;
    }
    _done.requestFocus();
    return KeyEventResult.handled;
  }

  /// The first row as the window opens.
  late final _first = _picked.firstOrNull ?? _offered.first.$1;

  /// The language of the interface first: most often it is the one looked for.
  late final _offered = () {
    final own = normalizeLanguage(context.l10n.localeName);
    return [
      ...kTrackLanguages.where((e) => e.$1 == own),
      ...kTrackLanguages.where((e) => e.$1 != own),
    ];
  }();

  late final List<String> _picked = [
    for (final c in widget.initial) ?normalizeLanguage(c),
  ];

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tv = KDensity.of(context).isTv;
    final edge = tv ? 4.0 : 0.0;
    final window = KWindow(
      key: const ValueKey('tracks-languages-dialog'),
      title: l.tracksLanguagesTitle,
      message: l.tracksLanguagesHint,
      actions: [
        KButton(
          label: l.commonCancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        KButton(
          key: const ValueKey('tracks-languages-done'),
          focusNode: _done,
          label: l.tracksLanguagesDone,
          primary: true,
          onPressed: () => Navigator.of(context).pop(List.of(_picked)),
        ),
      ],
      // The list scrolls, «Done» stays in sight.
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * (tv ? .42 : .46),
        ),
        // The list goes on under the edge, it is not cut there.
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: const [Colors.transparent, KColors.onArt],
            stops: [0, math.min(1, _fade / math.max(1, rect.height))],
          ).createShader(rect),
          child: SingleChildScrollView(
            // The white row keeps its round corners inside the list.
            padding: EdgeInsets.fromLTRB(edge, 2, edge, _fade),
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: _onKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The chosen ones first, in their order.
                  for (final (code, name) in [
                    for (final c in _picked) (c, languageName(c)),
                    for (final e in _offered)
                      if (!_picked.contains(e.$1)) e,
                  ])
                    SettingsTile(
                      key: ValueKey('tracks-language-$code'),
                      // The remote starts in the list.
                      autofocus: tv && code == _first,
                      icon: Icons.language,
                      leading: SizedBox(
                        width: 24,
                        child: _picked.contains(code)
                            ? _Place(_picked.indexOf(code) + 1)
                            : null,
                      ),
                      title: name,
                      toggled: _picked.contains(code),
                      trailing: const SizedBox.shrink(),
                      onTap: () => setState(() {
                        _picked.contains(code)
                            ? _picked.remove(code)
                            : _picked.add(code);
                      }),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!tv) return window;
    // «Back» of a remote keeps what was chosen, «Cancel» drops it.
    return PopScope<List<String>>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(List.of(_picked));
      },
      child: window,
    );
  }
}

/// The place of a chosen language in the order.
class _Place extends StatelessWidget {
  const _Place(this.place);

  final int place;

  @override
  Widget build(BuildContext context) {
    // A light disc says «chosen» from afar; on the white row of a remote it
    // turns dark.
    final onWhite =
        KDensity.of(context).isTv && Focus.of(context).hasPrimaryFocus;
    return SizedBox.square(
      dimension: 24,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: onWhite ? KColors.lens : KColors.focusFill,
        ),
        child: Center(
          child: MediaQuery.withNoTextScaling(
            child: Text(
              '$place',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: onWhite ? KColors.onArt : KColors.focusLabel,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
