// SPDX-License-Identifier: MPL-2.0
//
// TWI-035 (full builds only): «● Записать» on the live players (native and
// embed) and the channel page. The first press shows the ToS warning once
// (TWI-019), then the core starts recording the channel from now
// (`recordNow`, the profile's rule settings if any). While it records the
// button becomes «Идёт запись 1:23:45 · 2,1 ГБ» with «Остановить»; the
// native player also keeps a small REC badge on the video, which the OSD
// does not hide. The recording is a job of the core's queue: it goes on
// when the player closes, as long as the app runs (the snack bar says so),
// and when the broadcast ends it is finalised and announced (notice
// feeds). Store builds have none of this (ADR-0007): callers check
// `AppFlavor.twitchArchive`, and the widgets render nothing without it.
//
// With an own Kinolune server the button first asks where (SRV-016): here,
// this broadcast, or on the server, which then records every broadcast of
// the channel by itself. The server is signed in to Twitch on the way when
// it is not yet; its channels are in «Настройки → Сервер».

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../errors/friendly_errors.dart';
import '../../flavor.dart';
import '../../l10n/l10n.dart';
import '../../offline/offline_ui.dart' show formatOfflineSize;
import '../../services/app_services.dart';
import '../../sources/source_manager.dart';
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_archive.dart';
import '../../twitch/twitch_downloads.dart';
import '../../twitch/twitch_live_recordings.dart';
import '../server_owner_session.dart';
import '../server_twitch_section.dart';
import 'twitch_archive_screens.dart' show confirmRecordWarning;
import 'twitch_widgets.dart' show formatLength;
import '../../widgets/focusable.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/k_window.dart';
import '../detail_actions.dart';
import 'stream_parts.dart';

/// Time recorded so far: since the job was queued, else the media length.
Duration recordingElapsed(TwitchRecordingItem r, DateTime now) {
  final at = r.createdAt;
  if (at == null) return r.media;
  final d = now.difference(at);
  return d.isNegative ? Duration.zero : d;
}

/// Watches the recording of one channel and ticks once a second while it
/// runs.
mixin _RecordingWatch<T extends StatefulWidget> on State<T> {
  TwitchLiveRecordings? model;
  Timer? _tick;

  String get login;
  String? get userId;

  TwitchRecordingItem? get recording =>
      model?.activeFor(userId: userId, login: login);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final archive = AppFlavor.twitchArchive
        ? Services.of(context).visibleArchive
        : null;
    final next = archive == null ? null : TwitchLiveRecordings.of(archive);
    if (identical(next, model)) return;
    model?.removeListener(_changed);
    model = next?..addListener(_changed);
    // A build follows anyway.
    _syncTick();
  }

  void _changed() {
    _syncTick();
    if (mounted) setState(() {});
  }

  /// The one-second tick of the elapsed time, only while recording.
  void _syncTick() {
    final running = recording?.activity == RecordingActivity.active;
    if (running && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running) {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    model?.removeListener(_changed);
    super.dispose();
  }

  String status(BuildContext context, TwitchRecordingItem r) {
    final l = context.l10n;
    if (r.activity == RecordingActivity.paused) {
      return r.state == TwitchDownloadState.waiting ||
              r.waitingFor == 'resources'
          ? l.twitchRecordingWaiting
          : l.twitchRecordingPaused;
    }
    return l.twitchRecordLiveStatus(
      formatLength(recordingElapsed(r, DateTime.now())),
      formatOfflineSize(l, Localizations.localeOf(context), r.bytesDone),
    );
  }
}

/// Recording as a round button of a row (DSN-054): «● Записать»; while it
/// records the red dot breathes in the running ring, the name of the button
/// says «Идёт запись 1:23:45 · 2,1 ГБ», and a press offers «Остановить».
class TwitchRecordLiveButton extends StatefulWidget {
  const TwitchRecordLiveButton({
    super.key,
    required this.login,
    this.userId,
    this.onlyRecording = false,
  });

  /// The channel; [userId] when known (else the core looks it up).
  final String login;
  final String? userId;

  /// Nothing is drawn until a recording runs: it is started from a menu
  /// ([TwitchRecordLiveButtonState.start]).
  final bool onlyRecording;

  @override
  State<TwitchRecordLiveButton> createState() => TwitchRecordLiveButtonState();
}

/// Public for the menu of the player.
class TwitchRecordLiveButtonState extends State<TwitchRecordLiveButton>
    with _RecordingWatch {
  bool _busy = false;

  /// The channel is being recorded (or a recording is being prepared).
  bool get isRecording => _busy || recording != null;

  @override
  String get login => widget.login;

  @override
  String? get userId => widget.userId;

  void _snack(String text) =>
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));

  Future<void> start() async {
    final m = model;
    if (m == null || _busy) return;
    final services = Services.read(context);
    final servers = services.serverSetup == null
        ? const <ManagedSource>[]
        : [
            for (final s in services.managedSources)
              if (s.type == SourceType.kinolune) s,
          ];
    if (servers.isNotEmpty) {
      final where = await _askWhere(servers);
      if (where == null || !mounted) return;
      if (where.$1 case final server?) return _startOnServer(server);
    }
    if (!await confirmRecordWarning(context)) return;
    if (!mounted) return;
    final l = context.l10n;
    setState(() => _busy = true);
    try {
      await m.start(
        profileId: services.archiveProfileId,
        login: widget.login,
        userId: widget.userId,
      );
      if (mounted) _snack(l.twitchRecordLiveKeepsGoing);
    } on TwitchRecordError catch (e) {
      if (!mounted) return;
      _snack(switch (e.code) {
        'no_space' => l.twitchRecordLiveNoSpace,
        'archive_disabled' ||
        'native_off' ||
        'store_build' => l.twitchRecordLiveOff,
        _ => l.twitchRecordLiveError(errorText(l, e.code)),
      });
    } catch (e) {
      if (mounted) _snack(l.twitchRecordLiveError(errorTextOf(l, e)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Null: closed; `(null,)`: this device.
  Future<(ManagedSource?,)?> _askWhere(List<ManagedSource> servers) {
    final l = context.l10n;
    return pickInWindow<(ManagedSource?,)>(
      context,
      key: const ValueKey('twitch-record-where'),
      title: l.twitchRecordWhereTitle,
      choices: [
        (
          value: (null,),
          key: const ValueKey('twitch-record-here'),
          icon: Icons.devices_rounded,
          title: l.twitchRecordHere,
          detail: l.twitchRecordHereHint,
        ),
        for (final s in servers)
          (
            value: (s,),
            key: ValueKey('twitch-record-server-${s.id}'),
            icon: Icons.dns_outlined,
            title: l.twitchRecordOnServer(s.name),
            detail: l.twitchRecordOnServerHint,
          ),
      ],
    );
  }

  Future<void> _startOnServer(ManagedSource server) async {
    if (!await confirmRecordWarning(context) || !mounted) return;
    final session = await ownerSession(context, server);
    if (session == null || !mounted) return;
    final l = context.l10n;
    setState(() => _busy = true);
    try {
      final twitch = await session.twitch();
      if (!mounted) return;
      if (twitch == null || !twitch.available) {
        _snack(switch (twitch?.unavailableReason) {
          'disabled' => l.serverTwitchDisabled,
          'no_client_id' => l.serverTwitchNoClientId,
          _ => l.serverTwitchUnsupported,
        });
        return;
      }
      if (!twitch.signedIn && !await showServerTwitchSignIn(context, session)) {
        return;
      }
      // A channel the server has already keeps its settings.
      final known = (await session.twitchRules()).any(
        (r) => r.login == widget.login.toLowerCase() && r.rule.enabled,
      );
      final rule = known ? null : await session.setTwitchRule(widget.login);
      if (!mounted) return;
      _snack(
        l.twitchRecordOnServerDone(server.name, rule?.name ?? widget.login),
      );
    } catch (e) {
      if (mounted) _snack(serverTwitchErrorText(l, e, login: widget.login));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop(TwitchRecordingItem r) async {
    final m = model;
    if (m == null) return;
    final l = context.l10n;
    final ok = await showKDialog<bool>(
      context: context,
      builder: (context) => KWindow(
        key: const ValueKey('twitch-record-live-stop-dialog'),
        title: l.twitchRecordLiveStopTitle,
        message: l.twitchRecordLiveStopBody,
        actions: [
          KButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            label: l.commonCancel,
          ),
          KButton(
            key: const ValueKey('twitch-record-live-stop-confirm'),
            primary: true,
            onPressed: () => Navigator.of(context).pop(true),
            label: l.twitchRecordingStop,
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await m.stop(r.jobId);
      if (mounted) _snack(l.twitchRecordLiveStopped);
    } catch (e) {
      if (mounted) _snack(errorTextOf(l, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!AppFlavor.twitchArchive || model == null) {
      return const SizedBox.shrink();
    }
    final l = context.l10n;
    final r = recording;
    if (r == null) {
      if (!_busy && widget.onlyRecording) return const SizedBox.shrink();
      return DetailRoundButton(
        key: ValueKey(_busy ? 'twitch-record-live-busy' : 'twitch-record-live'),
        icon: Icons.fiber_manual_record_rounded,
        label: l.twitchRecordLiveTooltip,
        busy: _busy,
        onPressed: _busy ? null : () => unawaited(start()),
      );
    }
    final paused = r.activity == RecordingActivity.paused;
    final text = status(context, r);
    return Builder(
      builder: (context) => Tooltip(
        message: text,
        excludeFromSemantics: true,
        child: KFocusable(
          key: const ValueKey('twitch-record-live-recording'),
          radius: 999,
          light: false,
          semanticLabel: text,
          onActivate: () => unawaited(
            showDetailMenu(
              this.context,
              label: text,
              anchor: boxOf(context),
              sections: [
                DetailMenuSection(title: text, [
                  DetailMenuEntry(
                    key: const ValueKey('twitch-record-live-stop'),
                    icon: Icons.stop_rounded,
                    label: l.twitchRecordingStop,
                    onPick: () => _stop(r),
                  ),
                ]),
              ],
            ),
          ),
          builder: (context, active) {
            final ink = active ? KColors.focusLabel : KColors.onArt;
            return AnimatedContainer(
              duration: KMotion.focus,
              constraints: const BoxConstraints(minHeight: 42),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: active ? KColors.focusFill : KColors.overlay(0),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (paused)
                    Icon(Icons.pause_rounded, size: 16, color: ink)
                  else
                    const LiveDot(size: 10, breathing: true),
                  const SizedBox(width: 7),
                  ExcludeSemantics(
                    child: Text(
                      formatLength(recordingElapsed(r, DateTime.now())),
                      key: const ValueKey('twitch-record-live-status'),
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: ink,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A small «● REC 1:23:45» on the video of the native player, visible with
/// the OSD hidden; nothing while the channel is not recorded.
class TwitchRecordingBadge extends StatefulWidget {
  const TwitchRecordingBadge({super.key, required this.login, this.userId});

  final String login;
  final String? userId;

  @override
  State<TwitchRecordingBadge> createState() => _TwitchRecordingBadgeState();
}

class _TwitchRecordingBadgeState extends State<TwitchRecordingBadge>
    with _RecordingWatch {
  @override
  String get login => widget.login;

  @override
  String? get userId => widget.userId;

  @override
  Widget build(BuildContext context) {
    final r = recording;
    if (!AppFlavor.twitchArchive || r == null) {
      return const SizedBox.shrink();
    }
    final paused = r.activity == RecordingActivity.paused;
    return IgnorePointer(
      child: SafeArea(
        child: Align(
          alignment: Alignment.topRight,
          child: Padding(
            key: const ValueKey('twitch-recording-badge'),
            padding: const EdgeInsets.fromLTRB(16, 72, 16, 16),
            // The universal recording mark, like the dot.
            child: paused
                ? ArtMark(
                    urgent: true,
                    child: Text(
                      'REC ${formatLength(recordingElapsed(r, DateTime.now()))}', // l10n-ignore
                    ),
                  )
                : LiveMark(
                    breathing: true,
                    label:
                        'REC ${formatLength(recordingElapsed(r, DateTime.now()))}', // l10n-ignore
                  ),
          ),
        ),
      ),
    );
  }
}
