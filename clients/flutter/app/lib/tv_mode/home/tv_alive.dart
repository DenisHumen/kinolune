// SPDX-License-Identifier: MPL-2.0
//
// The large picture of Home comes alive (DSN-065, docs/design/tv-mode.md
// 10.1): 3 s after the focus came to stay the film's own trailer, a file on
// the disk or the server, plays over it, without sound, once. An online one
// needs a frame of its site that nothing covers, and there is no room for one
// here: such a film keeps its picture, and a show has the stills of what was
// watched ([TvSeenStills]). When it may play is up to the rules of
// every trailer (Settings, saving power, Reduce Motion); «Оживающие кадры» of
// the TV mode turns only this one off.

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../integration/library.dart';
import '../../services/app_services.dart';
import '../../trailers/trailer_controller.dart';
import 'tv_seen_stills.dart';

/// How long the focus stands before; the controller adds its own short delay.
const tvAliveAfter = Duration(milliseconds: 2700);

class TvAlive extends StatefulWidget {
  const TvAlive({super.key, required this.item, required this.stands});

  /// Whose trailer; null: a picture that stays one.
  final LibraryItem? item;

  /// The focus is on its card, and the person has moved it at least once: what
  /// they see first is the picture.
  final bool stands;

  @override
  State<TvAlive> createState() => _TvAliveState();
}

class _TvAliveState extends State<TvAlive> {
  TrailerController? _controller;
  Timer? _dwell;
  ValueListenable<TickerModeData>? _ticker;
  bool _covered = false;

  /// The stills have been shown, or something came over them: once is enough.
  bool _stills = false, _stillsOver = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ticker = TickerMode.getValuesNotifier(context);
    if (ticker != _ticker) {
      _ticker?.removeListener(_onTicker);
      _ticker = ticker..addListener(_onTicker);
      _covered = !ticker.value.enabled;
    }
    _controller?.setReduceMotion(MediaQuery.disableAnimationsOf(context));
    _sync();
  }

  @override
  void didUpdateWidget(TvAlive old) {
    super.didUpdateWidget(old);
    // Away from the card it is over: coming back it waits again.
    if (old.item?.id != widget.item?.id || !widget.stands) _drop();
    _sync();
  }

  @override
  void dispose() {
    _ticker?.removeListener(_onTicker);
    _drop();
    super.dispose();
  }

  void _onTicker() {
    _covered = !(_ticker?.value.enabled ?? true);
    _sync();
  }

  void _drop() {
    _dwell?.cancel();
    _dwell = null;
    _controller?.dispose();
    _controller = null;
    _stills = _stillsOver = false;
  }

  void _sync() {
    if (_controller case final c?) {
      c.setCovered(_covered);
      return;
    }
    if (widget.item == null || !widget.stands || _covered) {
      _dwell?.cancel();
      _dwell = null;
      return;
    }
    _dwell ??= Timer(tvAliveAfter, _start);
  }

  void _start() {
    // Somebody listens to music: the screen stays quiet too.
    if (!mounted) return;
    final services = Services.read(context);
    if (services.music.playing || !services.tvMode.livingStills.value) return;
    final c = TrailerController(item: widget.item!, loop: false)
      ..setReduceMotion(MediaQuery.disableAnimationsOf(context))
      // No frame of an online trailer here.
      ..setFrameFits(false);
    c.addListener(() {
      if (!mounted || _controller != c) return;
      setState(() {
        if (c.backdropMoves && widget.item!.kind == ItemKind.show) {
          _stills = true;
        } else if (_stills) {
          _stillsOver = true;
        }
      });
    });
    _controller = c;
    unawaited(c.load(context));
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final video = c != null && !c.ended && c.mode == TrailerBannerMode.fullBleed
        ? c.surface
        : null;
    if (video == null) {
      return AnimatedSwitcher(
        // They go with the focus, not at a stroke.
        duration: const Duration(milliseconds: 300),
        layoutBuilder: (now, before) =>
            Stack(fit: StackFit.expand, children: [...before, ?now]),
        child: c != null && _stills && !_stillsOver
            ? TvSeenStills(
                key: ValueKey(widget.item!.id),
                show: widget.item!,
                onOver: () {
                  if (mounted && _controller == c) {
                    setState(() => _stillsOver = true);
                  }
                },
              )
            : const SizedBox.expand(),
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: video.showing,
      builder: (context, showing, child) => AnimatedOpacity(
        key: const ValueKey('tv-first-alive'),
        opacity: showing ? 1 : 0,
        duration: const Duration(milliseconds: 700),
        child: child,
      ),
      child: video.build(context),
    );
  }
}
