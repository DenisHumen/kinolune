// SPDX-License-Identifier: MPL-2.0

/// META-042: anime recognised by its frames is on by default, and the user
/// is told once, before the first frames leave the device, that a few
/// frames go to trace.moe — a third-party service.
///
/// The card shows on the home screen while the switch is on, the notice
/// was not answered and the next metadata run would send frames
/// ([AppServices.framesAwaitingNotice]). Until it is answered nothing is
/// sent (ADR-0105). «Понятно» lets the frames go and starts the search;
/// «Выключить» turns the switch off. Either way the card never shows
/// again; the switch stays in Settings → Library & sources → Metadata.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../start/first_frame.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/notice_card.dart';

/// The home card of the one-time trace.moe notice.
class FrameSearchNoticeBanner extends StatefulWidget {
  const FrameSearchNoticeBanner({super.key});

  @override
  State<FrameSearchNoticeBanner> createState() =>
      _FrameSearchNoticeBannerState();
}

class _FrameSearchNoticeBannerState extends State<FrameSearchNoticeBanner>
    with FirstFramePart {
  AppServices? _services;
  StreamSubscription<void>? _sub;
  int _pending = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    if (identical(services, _services)) return;
    _services?.frameSearchNoticeSeen.removeListener(_load);
    _services?.animeFrameSearch.removeListener(_load);
    _sub?.cancel();
    _services = services
      ..frameSearchNoticeSeen.addListener(_load)
      ..animeFrameSearch.addListener(_load);
    final lib = services.library;
    // New works after a scan or a metadata run may be ones to send.
    _sub = lib is RustLibrary ? lib.dataChanges.listen((_) => _load()) : null;
    _load();
  }

  @override
  void dispose() {
    _services?.frameSearchNoticeSeen.removeListener(_load);
    _services?.animeFrameSearch.removeListener(_load);
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final n = await _services?.framesAwaitingNotice() ?? 0;
    partRead();
    if (mounted && n != _pending) setState(() => _pending = n);
  }

  @override
  Widget build(BuildContext context) {
    final services = _services;
    if (_pending == 0 || services == null) return const SizedBox.shrink();
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(d.pageInsets.left, 8, d.pageInsets.right, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FrameSearchNoticeCard(
          onOk: () => unawaited(services.acknowledgeFrameSearchNotice()),
          onTurnOff: () => unawaited(services.setAnimeFrameSearch(false)),
        ),
      ),
    );
  }
}

/// What the notice says: one line, the rest behind «Подробнее» (BUG-220),
/// with «Понятно» and «Выключить».
class FrameSearchNoticeCard extends StatelessWidget {
  const FrameSearchNoticeCard({
    super.key,
    required this.onOk,
    required this.onTurnOff,
  });

  final VoidCallback onOk;
  final VoidCallback onTurnOff;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return NoticeCard(
      key: const ValueKey('home-frame-search-notice'),
      icon: Icons.image_search_outlined,
      title: l.frameSearchNoticeTitle,
      short: l.frameSearchNoticeShort,
      moreKey: const ValueKey('frame-search-notice-more'),
      body: l.frameSearchNoticeBody,
      where: l.frameSearchNoticeWhere,
      okKey: const ValueKey('frame-search-notice-ok'),
      onOk: onOk,
      offKey: const ValueKey('frame-search-notice-off'),
      onTurnOff: onTurnOff,
    );
  }
}

/// «Распознано по кадрам (trace.moe)» on the Detail page (META-042): the
/// title was recognised by its frames.
class RecognizedByFramesLine extends StatelessWidget {
  const RecognizedByFramesLine({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    return Row(
      key: const ValueKey('detail-recognized-by-frames'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.image_search_outlined,
          size: d.type.caption + 3,
          color: KColors.textSecondaryOnArt,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            context.l10n.detailRecognizedByFrames,
            style: theme.textTheme.labelMedium?.copyWith(
              color: KColors.textSecondaryOnArt,
            ),
          ),
        ),
      ],
    );
  }
}
