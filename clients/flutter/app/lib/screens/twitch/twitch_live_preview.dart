// SPDX-License-Identifier: MPL-2.0
//
// TWI-021: on a TV a live card plays its stream without sound once the
// remote's focus has rested on it for a second. The video lies over the
// card's still frame and fades in with its first picture; moving on closes
// it at once, so only one stream ever plays.
//
// Only our own player does it (full builds, TWI-014): the official embed
// may not be shown muted in a corner. The trailer settings apply here too
// (UI-036): «Никогда», «Только Wi-Fi», Battery Saver and Reduce Motion keep
// the still frame.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../platform/form_factor.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart';
import '../../trailers/trailer_platform.dart';
import '../../trailers/trailer_settings.dart';
import '../../twitch/twitch_service.dart';
import 'twitch_multiview_screen.dart';

/// How long the focus rests on a card before its stream plays.
const twitchPreviewDelay = Duration(seconds: 1);

/// The variant of a preview: a card is at most ~480 px wide on a 1080p TV.
const twitchPreviewQuality = '360';

/// Whether live cards play here at all: a TV with our own Twitch player.
bool twitchPreviewSupported(BuildContext context) {
  if (FormFactorScope.of(context) != FormFactor.tv) return false;
  final services = context.getInheritedWidgetOfExactType<Services>()?.notifier;
  if (services == null) return false;
  final TwitchService twitch = services.twitch;
  return twitch.playRoute == TwitchPlayRoute.native &&
      twitchMultiviewSource(twitch) != null;
}

/// The muted live video over the still frame of the card of [login] while
/// it is [focused]. Draws nothing until there is a picture.
class TwitchLivePreview extends StatefulWidget {
  const TwitchLivePreview({
    super.key,
    required this.login,
    required this.focused,
  });

  final String login;
  final bool focused;

  @override
  State<TwitchLivePreview> createState() => _TwitchLivePreviewState();
}

class _TwitchLivePreviewState extends State<TwitchLivePreview>
    with WidgetsBindingObserver {
  Timer? _rest;
  NativeMultiviewStream? _stream;

  /// Counts starts: an answer of an older one is dropped.
  var _turn = 0;
  var _foreground = true;

  /// False while another page covers this one.
  var _onScreen = true;

  bool get _wanted => widget.focused && _foreground && _onScreen;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onScreen =
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    _update();
  }

  @override
  void didUpdateWidget(TwitchLivePreview old) {
    super.didUpdateWidget(old);
    if (old.login != widget.login) _stop();
    _update();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_wanted) setState(_stop);
    _update();
  }

  void _update() {
    if (!_wanted) {
      _stop();
    } else if (_stream == null && _rest == null) {
      _rest = Timer(twitchPreviewDelay, () => unawaited(_start()));
    }
  }

  Future<void> _start() async {
    final turn = ++_turn;
    if (!twitchPreviewSupported(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    final services = Services.read(context);
    final platform = TrailerPlatform.instance;
    final settings = await TrailerSettings.read(services.preferences);
    if (settings.autoplay == TrailerAutoplay.never) return;
    if (settings.autoplay == TrailerAutoplay.wifiOnly &&
        await platform.metered()) {
      return;
    }
    if (await platform.powerSaving()) return;
    if (!mounted || turn != _turn || !_wanted) return;
    final source = twitchMultiviewSource(services.twitch);
    if (source == null) return;
    setState(() {
      _stream = twitchPreviewStream(
        services,
        source,
        widget.login,
        quality: twitchPreviewQuality,
      );
    });
  }

  void _stop() {
    _turn++;
    _rest?.cancel();
    _rest = null;
    _stream?.dispose();
    _stream = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stream = _stream;
    if (stream == null) return const SizedBox.shrink();
    return ExcludeSemantics(
      child: IgnorePointer(
        child: ValueListenableBuilder<bool>(
          valueListenable: stream.picture,
          builder: (context, showing, child) => AnimatedOpacity(
            key: ValueKey('twitch-live-preview-${widget.login}'),
            opacity: showing ? 1 : 0,
            duration: KMotion.crossfadeArt,
            curve: Curves.easeOut,
            child: child,
          ),
          child: stream.build(context),
        ),
      ),
    );
  }
}
