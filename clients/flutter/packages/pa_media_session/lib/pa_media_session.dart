// SPDX-License-Identifier: MPL-2.0

/// What plays, shown and controlled by the system (PLAY-DSK-006).
///
/// iPhone, iPad and Mac: the native part of this package answers the channel
/// `app.kinolune/media_session` by itself. Linux: [MprisSession].
library;

export 'src/mpris.dart';
