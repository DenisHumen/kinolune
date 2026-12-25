// SPDX-License-Identifier: MPL-2.0

/// Nothing: this build has no Apple engine of our own (PLAY-APL-014). The app
/// never imports the package; it asks the native side
/// (`AppleEngine.probe` in pa_player).
library;
