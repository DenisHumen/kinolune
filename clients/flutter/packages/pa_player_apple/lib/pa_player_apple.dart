// SPDX-License-Identifier: MPL-2.0
/// Apple player for iOS, iPadOS and macOS (PLAY-APL-004, ADR-0003, ADR-0035).
///
/// Video plays in a native view controller: the AlphaPlayerKit engine
/// (our LGPL-2.1 libmpv) renders into a Metal view, and the OSD is a second
/// Flutter engine (`osdMain` by default) drawn transparently above it, the
/// same model as `pa_player_android`. The plugin also runs picture in
/// picture, the AirPlay picker, Now Playing with lock screen and headphone
/// controls, and the iOS audio session for background playback.
///
/// - In the app: [PaPlayerApple.open] starts playback and completes with the
///   final engine state when the player closes (for resume);
///   [PaPlayerApple.prewarmOsd] starts the OSD engine ahead of time.
/// - In the OSD entrypoint: [PlayerOsdBridge] sends commands of the
///   `PlayerEngine` contract, PiP and AirPlay, and receives events and state.
library;

export 'src/osd_bridge.dart';
export 'src/player.dart';
