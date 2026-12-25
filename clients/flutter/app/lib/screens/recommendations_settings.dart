// SPDX-License-Identifier: MPL-2.0
//
// «Персональные подборки» (LIB-032, DSN-018, ADR-0241): whether the row «Для
// вас сейчас» follows what the active profile watches here, how much is
// remembered, and forgetting it. Everything is computed and kept on this
// device; the numbers are all that is shown: a list of what was watched
// would itself be a history on a screen others see. In a restricted profile
// the whole of Settings asks for the parent PIN.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/for_you.dart';
import '../services/app_services.dart';
import '../widgets/k_overlays.dart';
import '../widgets/settings_tiles.dart';

class RecommendationsSettingsSection extends StatefulWidget {
  const RecommendationsSettingsSection({super.key});

  @override
  State<RecommendationsSettingsSection> createState() =>
      _RecommendationsSettingsSectionState();
}

class _RecommendationsSettingsSectionState
    extends State<RecommendationsSettingsSection> {
  ForYouController? _forYou;
  RecommendationsState? _state;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final forYou = Services.of(context).forYou;
    if (identical(forYou, _forYou)) return;
    _forYou?.removeListener(_read);
    _forYou = forYou..addListener(_read);
    unawaited(_read());
  }

  @override
  void dispose() {
    _forYou?.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final forYou = _forYou!;
    if (!forYou.available) return;
    RecommendationsState? state;
    try {
      state = await forYou.state();
    } catch (e) {
      debugPrint('For you: ${e.runtimeType}');
    }
    if (mounted && state != null) setState(() => _state = state);
  }

  /// Runs [change] and says how it went.
  Future<void> _run(Future<void> Function() change, String done) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = context.l10n.settingsRecommendationsFailed;
    var said = done;
    try {
      await change();
    } catch (e) {
      debugPrint('For you: ${e.runtimeType}');
      said = failed;
    }
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
    await _read();
  }

  Future<void> _switch(bool on) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = context.l10n.settingsRecommendationsFailed;
    try {
      await _forYou!.setEnabled(on);
    } catch (e) {
      debugPrint('For you: ${e.runtimeType}');
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(failed)));
    }
  }

  Future<void> _clear() async {
    final l = context.l10n;
    final sure = await showKDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('settings-recommendations-clear-dialog'),
        title: Text(l.settingsRecommendationsClear),
        content: Text(l.settingsRecommendationsClearBody),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('settings-recommendations-clear-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.commonClear),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await _run(_forYou!.clear, l.settingsRecommendationsClearDone);
  }

  String _kept(BuildContext context, RecommendationsState s) {
    final l = context.l10n;
    final since = s.since;
    if (s.viewings == 0 || since == null) {
      return l.settingsRecommendationsKeptNothing;
    }
    final locale = Localizations.localeOf(context).toLanguageTag();
    return l.settingsRecommendationsKeptSince(
      s.viewings,
      DateFormat.yMMMMd(locale).format(since),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final state = _state;
    return SettingsSection(
      key: const ValueKey('settings-section-recommendations'),
      icon: Icons.auto_awesome_outlined,
      title: l.settingsRecommendationsTitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.recommendationsEnabled,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-recommendations'),
            icon: Icons.auto_awesome_outlined,
            title: l.settingsRecommendationsSwitch,
            subtitle: l.settingsRecommendationsSwitchSubtitle,
            subtitleLines: 3,
            value: on,
            onChanged: (on) => unawaited(_switch(on)),
          ),
        ),
        if (state != null) ...[
          ValueListenableBuilder<bool>(
            valueListenable: services.recommendationsEnabled,
            builder: (context, on, _) => SettingsTile(
              key: const ValueKey('settings-recommendations-kept'),
              icon: Icons.history_rounded,
              title: l.settingsRecommendationsKept,
              subtitle: on
                  ? _kept(context, state)
                  : l.settingsRecommendationsKeptOff(_kept(context, state)),
              subtitleLines: 2,
            ),
          ),
          if (state.hidden > 0)
            SettingsTile(
              key: const ValueKey('settings-recommendations-hidden'),
              icon: Icons.not_interested_rounded,
              title: l.settingsRecommendationsHidden,
              subtitle: l.settingsRecommendationsHiddenCount(state.hidden),
              trailing: TextButton(
                key: const ValueKey('settings-recommendations-back'),
                onPressed: () => unawaited(
                  _run(
                    _forYou!.showAll,
                    l.settingsRecommendationsHiddenBackDone,
                  ),
                ),
                child: Text(l.settingsRecommendationsHiddenBack),
              ),
            ),
          SettingsTile(
            key: const ValueKey('settings-recommendations-clear'),
            icon: Icons.delete_outline_rounded,
            title: l.settingsRecommendationsClear,
            onTap: () => unawaited(_clear()),
          ),
        ],
      ],
    );
  }
}
