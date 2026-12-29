// SPDX-License-Identifier: MPL-2.0
//
// The player of a TV while nothing comes (DSN-068, docs/design/tv-mode.md
// 10.5): nothing for the first moment, so that a short stop does not blink,
// then the ring with the light running round it, and after five seconds a
// word about what it waits for.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../../ui/tokens.dart';

class TvWaiting extends StatefulWidget {
  const TvWaiting({super.key, this.word});

  /// Null: there is nothing to say (a file on this device).
  final String? word;

  static const silence = Duration(milliseconds: 400);
  static const patience = Duration(seconds: 5);

  @override
  State<TvWaiting> createState() => _TvWaitingState();
}

class _TvWaitingState extends State<TvWaiting> {
  bool _ring = false, _said = false;
  late final List<Timer> _timers = [
    Timer(TvWaiting.silence, () => setState(() => _ring = true)),
    Timer(TvWaiting.patience, () => setState(() => _said = true)),
  ];

  @override
  void initState() {
    super.initState();
    _timers;
  }

  @override
  void dispose() {
    for (final t in _timers) {
      t.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ring) return const SizedBox.shrink();
    final word = widget.word;
    return Center(
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          const SizedBox.square(
            key: ValueKey('tv-waiting'),
            dimension: 60,
            child: PaMoonRing(busy: true, scale: 1.3),
          ),
          // Under the ring, which stays in the centre.
          if (_said && word != null)
            Positioned(
              top: 72,
              child: Semantics(
                liveRegion: true,
                child: Text(
                  word,
                  key: const ValueKey('tv-waiting-word'),
                  softWrap: false,
                  style: TextStyle(
                    color: PaTokens.text,
                    fontSize: 15.5,
                    shadows: [
                      Shadow(
                        color: PaTokens.sunken.withValues(alpha: .75),
                        blurRadius: 14,
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
