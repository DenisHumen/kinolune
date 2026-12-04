// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/widgets.dart';

import 'ui_sound.dart';
import 'ui_sounds.dart';

/// Plays [sound] once when it first appears (an error page), not on every
/// rebuild.
class UiSoundOnShow extends StatefulWidget {
  const UiSoundOnShow({super.key, required this.sound, required this.child});

  final UiSound sound;
  final Widget child;

  @override
  State<UiSoundOnShow> createState() => _UiSoundOnShowState();
}

class _UiSoundOnShowState extends State<UiSoundOnShow> {
  @override
  void initState() {
    super.initState();
    UiSounds.play(widget.sound);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
