// SPDX-License-Identifier: MPL-2.0
//
// Settings → Twitch → quiet hours of live notifications (TWI-050): a
// switch and, while on, the start and end times. During them notifications
// still arrive, silently (live_notifications.dart, [LiveQuietHours]).

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/time_window.dart';
import 'live_notifications.dart';

/// The quiet-hours rows of [live]; nothing while notifications are off.
class LiveQuietHoursTiles extends StatelessWidget {
  const LiveQuietHoursTiles({super.key, required this.live});

  final LiveNotificationController live;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: live,
    builder: (context, _) {
      if (!live.enabled) return const SizedBox.shrink();
      final l = context.l10n;
      final q = live.quietHours;
      final from = _format(context, q.from);
      final to = _format(context, q.to);
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingsSwitchTile(
            key: const ValueKey('settings-twitch-live-quiet-hours'),
            icon: Icons.bedtime_outlined,
            title: l.settingsTwitchLiveQuietHours,
            subtitle: q.on
                ? l.settingsTwitchLiveQuietHoursOn(from, to)
                : l.settingsTwitchLiveQuietHoursOff,
            value: q.on,
            onChanged: (on) => live.setQuietHours(q.copyWith(on: on)),
          ),
          if (q.on) ...[
            SettingsTile(
              key: const ValueKey('settings-twitch-live-quiet-from'),
              icon: Icons.schedule,
              title: l.settingsTwitchLiveQuietFrom,
              value: from,
              onTap: () => _pick(
                context,
                l.settingsTwitchLiveQuietFrom,
                q.from,
                (m) => q.copyWith(from: m),
              ),
            ),
            SettingsTile(
              key: const ValueKey('settings-twitch-live-quiet-to'),
              icon: Icons.schedule,
              title: l.settingsTwitchLiveQuietTo,
              value: to,
              onTap: () => _pick(
                context,
                l.settingsTwitchLiveQuietTo,
                q.to,
                (m) => q.copyWith(to: m),
              ),
            ),
          ],
        ],
      );
    },
  );

  static TimeOfDay _time(int minutes) =>
      TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60);

  static String _format(BuildContext context, int minutes) =>
      MaterialLocalizations.of(context).formatTimeOfDay(
        _time(minutes),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );

  Future<void> _pick(
    BuildContext context,
    String title,
    int minutes,
    LiveQuietHours Function(int minutes) apply,
  ) async {
    final t = await pickTime(
      context,
      title: '${context.l10n.settingsTwitchLiveQuietHours}: $title',
      initial: _time(minutes),
    );
    if (t == null) return;
    await live.setQuietHours(apply(t.hour * 60 + t.minute));
  }
}
