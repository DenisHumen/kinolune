// SPDX-License-Identifier: MPL-2.0
//
// Said once per profile when a signed-in chat opens (TWI-053): the user's
// conversations are kept on this device, with «Turn off» beside it.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_services.dart';
import '../../../services/preferences.dart';
import '../../../theme/kinolune_theme.dart';

class HistoryNote extends StatefulWidget {
  const HistoryNote({super.key});

  @override
  State<HistoryNote> createState() => _HistoryNoteState();
}

class _HistoryNoteState extends State<HistoryNote> {
  var _started = false;
  var _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_check());
  }

  Future<void> _check() async {
    final services = Services.read(context);
    final history = services.visibleHistory;
    if (history == null) return;
    try {
      final profile = (await services.profiles?.activeProfile())?.syncId;
      final key = Preferences.twitchHistoryNote(profile ?? 'default');
      if (await services.preferences.read(key) == 'true') return;
      if (!(await history.status()).keep || !mounted) return;
      setState(() => _shown = true);
      await services.preferences.write(key, 'true');
    } catch (e) {
      debugPrint('Chat history note: $e');
    }
  }

  Future<void> _off() async {
    setState(() => _shown = false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l = context.l10n;
    var said = l.twitchHistoryOff;
    try {
      await Services.read(context).visibleHistory?.setKeep(false);
    } catch (e) {
      debugPrint('Chat history: $e');
      said = l.twitchHistoryNotSaved;
    }
    messenger?.showSnackBar(SnackBar(content: Text(said)));
  }

  @override
  Widget build(BuildContext context) {
    if (!_shown) return const SizedBox.shrink();
    final l = context.l10n;
    final d = KDensity.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        key: const ValueKey('twitch-history-note'),
        padding: EdgeInsets.fromLTRB(d.gap / 2, 0, d.gap / 4, d.gap / 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                l.twitchHistoryNote,
                style: TextStyle(
                  fontSize: d.type.caption,
                  color: KColors.textSecondary,
                ),
              ),
            ),
            TextButton(
              key: const ValueKey('twitch-history-note-off'),
              onPressed: _off,
              child: Text(l.twitchHistoryNoteOff),
            ),
            IconButton(
              key: const ValueKey('twitch-history-note-close'),
              tooltip: l.twitchClose,
              icon: const Icon(Icons.close_rounded),
              onPressed: () => setState(() => _shown = false),
            ),
          ],
        ),
      ),
    );
  }
}
