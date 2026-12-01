// SPDX-License-Identifier: MPL-2.0
// A minimal OSD for the runner: close, play/pause, ±10 s, seek bar, picture
// in picture and AirPlay. Tap the video to show or hide it.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_player_apple/pa_player_apple.dart';

void runOsd() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(OsdApp(osd: PlayerOsdBridge()));
}

class OsdApp extends StatelessWidget {
  const OsdApp({super.key, required this.osd});

  final PlayerOsdBridge osd;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(brightness: Brightness.dark, scaffoldBackgroundColor: Colors.transparent),
    color: Colors.transparent,
    home: Osd(osd: osd),
  );
}

class Osd extends StatefulWidget {
  const Osd({super.key, required this.osd});

  final PlayerOsdBridge osd;

  @override
  State<Osd> createState() => _OsdState();
}

class _OsdState extends State<Osd> {
  bool _visible = true;
  Timer? _hide;

  PlayerOsdBridge get osd => widget.osd;

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  void _toggle() {
    setState(() => _visible = !_visible);
    if (_visible) _scheduleHide();
  }

  Future<void> _run(Future<void> Function() command) async {
    _scheduleHide();
    try {
      await command();
    } on Exception catch (e) {
      debugPrint('pa_player_apple example: $e');
    }
  }

  static String _time(int ms) {
    final s = ms ~/ 1000;
    final mm = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return s >= 3600 ? '${s ~/ 3600}:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: _toggle,
    child: AnimatedOpacity(
      opacity: _visible ? 1 : 0,
      duration: const Duration(milliseconds: 200),
      child: IgnorePointer(
        ignoring: !_visible,
        child: ValueListenableBuilder(
          valueListenable: osd.state,
          builder: (context, state, _) {
            final position = (state['position_ms'] as num?)?.toInt() ?? 0;
            final duration = (state['duration_ms'] as num?)?.toInt() ?? 0;
            final playing = state['playing'] == true;
            return DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x99000000), Color(0x00000000), Color(0x00000000), Color(0x99000000)],
                ),
              ),
              child: SafeArea(
                child: Column(
                  children: [
                    Row(
                      children: [
                        IconButton(icon: const Icon(Icons.close), onPressed: () => _run(osd.close)),
                        const Spacer(),
                        ValueListenableBuilder(
                          valueListenable: osd.pictureInPictureSupported,
                          builder: (context, supported, _) => supported
                              ? IconButton(
                                  icon: const Icon(Icons.picture_in_picture_alt),
                                  onPressed: () => _run(osd.startPictureInPicture),
                                )
                              : const SizedBox.shrink(),
                        ),
                        IconButton(icon: const Icon(Icons.airplay), onPressed: () => _run(osd.showRoutePicker)),
                      ],
                    ),
                    const Spacer(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          iconSize: 40,
                          icon: const Icon(Icons.replay_10),
                          onPressed: () => _run(() => osd.seek((position - 10000).clamp(0, duration))),
                        ),
                        const SizedBox(width: 32),
                        IconButton(
                          iconSize: 56,
                          icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                          onPressed: () => _run(playing ? osd.pause : osd.play),
                        ),
                        const SizedBox(width: 32),
                        IconButton(
                          iconSize: 40,
                          icon: const Icon(Icons.forward_10),
                          onPressed: () => _run(() => osd.seek((position + 10000).clamp(0, duration))),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        children: [
                          Text(_time(position)),
                          Expanded(
                            child: Slider(
                              value: duration > 0 ? position.clamp(0, duration).toDouble() : 0,
                              max: duration > 0 ? duration.toDouble() : 1,
                              onChanged: duration > 0 ? (v) => _run(() => osd.seek(v.round())) : null,
                            ),
                          ),
                          Text(_time(duration)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
