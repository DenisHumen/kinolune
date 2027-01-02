// SPDX-License-Identifier: MPL-2.0
//
// An empty library on a TV (DSN-074, docs/design/tv-mode.md 10.13): what was
// found on the network is there as ready lines, «OK» connects it. From a sofa
// nobody types an address that the app can see by itself.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../screens/add_source_dialog.dart'
    show addDiscoveredSource, sourceKindBadge;
import '../../services/app_services.dart';
import '../../sources/discovery.dart';
import '../../sources/source_text.dart' show sourceTypeLabel;
import '../../widgets/focusable.dart';
import '../parts/tv_parts.dart';

class TvFoundSources extends StatefulWidget {
  const TvFoundSources({super.key});

  /// More of them are behind «Добавить источник».
  static const most = 3;

  @override
  State<TvFoundSources> createState() => _TvFoundSourcesState();
}

class _TvFoundSourcesState extends State<TvFoundSources> {
  StreamSubscription<List<DiscoveredSource>>? _sub;
  Timer? _stop;
  List<DiscoveredSource> _found = const [];

  /// Being connected.
  DiscoveredSource? _busy;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    if (_sub != null || !services.discovery.supported) return;
    _sub = services.discovery.watch().listen((list) {
      if (!mounted) return;
      final l = context.l10n;
      setState(
        () => _found = [
          for (final d in list)
            if (sourceKindBadge(l, services, d.type) == null) d,
        ],
      );
    }, onError: (Object _) {});
    // As long as the button of a window looks (FoundNearbyButton).
    _stop = Timer(const Duration(minutes: 2), () => _sub?.cancel());
  }

  @override
  void dispose() {
    _stop?.cancel();
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _add(DiscoveredSource d) async {
    if (_busy != null) return;
    setState(() => _busy = d);
    try {
      await addDiscoveredSource(context, d);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_found.isEmpty) return const SizedBox.shrink();
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    // At 130 % two lines and the buttons are what fits.
    final room = MediaQuery.sizeOf(context).height < 480
        ? TvFoundSources.most - 1
        : TvFoundSources.most;
    return Padding(
      padding: EdgeInsets.only(bottom: tvPx(32)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: tvPx(880)),
        child: Column(
          key: const ValueKey('tv-found-sources'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, d) in _found.take(room).indexed) ...[
              if (i > 0) SizedBox(height: tvPx(8)),
              KFocusable(
                key: ValueKey('tv-found-$i'),
                onActivate: () => unawaited(_add(d)),
                radius: tvPx(24),
                focusScale: 1,
                light: false,
                shadow: false,
                frame: false,
                semanticLabel:
                    '${d.name}, ${sourceTypeLabel(l, d.type)}. '
                    '${l.onboardingFindAdd}',
                builder: (context, focused) {
                  final ink = TvMatte.ink(focused: focused);
                  return ExcludeSemantics(
                    child: TvMatte(
                      focused: focused,
                      radius: tvPx(24),
                      padding: EdgeInsets.symmetric(horizontal: tvPx(32)),
                      // Large text of the system makes the line higher.
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: tvPx(104)),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    d.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.titleMedium?.copyWith(
                                      fontSize: tvPx(29),
                                      color: ink,
                                    ),
                                  ),
                                  Text(
                                    sourceTypeLabel(l, d.type),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.bodyMedium?.copyWith(
                                      fontSize: tvPx(25),
                                      color: focused
                                          ? TvColours.onFocusSecond
                                          : TvColours.textSecond,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(width: tvPx(24)),
                            if (identical(_busy, d))
                              SizedBox.square(
                                dimension: tvPx(36),
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: ink,
                                ),
                              )
                            else
                              Icon(
                                Icons.add_rounded,
                                size: tvPx(40),
                                color: ink,
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}
