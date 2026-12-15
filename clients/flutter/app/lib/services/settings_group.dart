// SPDX-License-Identifier: MPL-2.0

/// The groups of the top level of Settings, in order (DSN-029): what the
/// app shows first (the library, the main thing to set up), then how it
/// plays and looks, who watches, other devices, Twitch, and the app itself.
/// Each group remembers its own «Дополнительно» (ADR-0232); the names are
/// stored in preferences, so do not rename them.
enum SettingsGroup {
  library,
  playback,
  interface,
  profile,
  devices,
  twitch,
  about,
}
