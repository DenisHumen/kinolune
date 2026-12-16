// SPDX-License-Identifier: MPL-2.0
//
// The name and avatar colour of the active profile as the first-run setup
// (UI-004) and Settings show them. On the Rust core they live in the
// core's profile (LIB-012, `LibraryProfiles`); a profile the UI-004 setup
// kept in Preferences is moved there once. Libraries without profiles keep
// it in Preferences.

import 'dart:ui' show Color;

import '../integration/library.dart' show LibraryProfile;

/// How the user watches (STRATEGY §1, modes A/B/C).
enum AppMode {
  /// A: the app alone, with folders and network shares.
  app,

  /// B: our own server (`alpha-media`) on the LAN.
  server,

  /// C: an existing Plex, Jellyfin or Emby server.
  mediaServer;

  static AppMode? fromName(String? name) =>
      values.where((m) => m.name == name).firstOrNull;
}

/// Avatar colours of the local profile, by index (the index is stored: the
/// order stays). Calm tones beside the palette, ≥ 4.5:1 under the white
/// initial (DSN-044).
const kProfileAvatarColors = <Color>[
  Color(0xFF7A4A55),
  Color(0xFF4F6275),
  Color(0xFF4E6B58),
  Color(0xFF7D6138),
  Color(0xFF8A4C3D),
  Color(0xFF7A5270),
  Color(0xFF5F6066),
  Color(0xFF43696A),
];

class LocalProfile {
  const LocalProfile({required this.name, this.avatar = 0});

  final String name;

  /// Index into [kProfileAvatarColors].
  final int avatar;

  Color get color =>
      kProfileAvatarColors[avatar.clamp(0, kProfileAvatarColors.length - 1)];

  /// The first letter of the name (code point), for the avatar circle.
  String get initial {
    final runes = name.trim().runes;
    return runes.isEmpty ? '' : String.fromCharCode(runes.first).toUpperCase();
  }

  Map<String, Object?> toJson() => {'name': name, 'avatar': avatar};

  /// The avatar as the core profile stores it (LIB-012).
  String get avatarRef => 'color:$avatar';

  /// The name and avatar of a core profile; null while it has no name.
  static LocalProfile? fromCore(LibraryProfile p) {
    if (p.name.trim().isEmpty) return null;
    // `color:<c>` or `icon:<i>:<c>` (UI-015): the colour is last.
    final parts = (p.avatar ?? '').split(':');
    final index =
        parts.length >= 2 && (parts[0] == 'color' || parts[0] == 'icon')
        ? int.tryParse(parts.last)
        : null;
    final valid =
        index != null && index >= 0 && index < kProfileAvatarColors.length;
    return LocalProfile(name: p.name, avatar: valid ? index : 0);
  }

  /// Null for anything that is not a stored profile.
  static LocalProfile? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'];
    final avatar = json['avatar'];
    if (name is! String || name.trim().isEmpty) return null;
    return LocalProfile(name: name, avatar: avatar is int ? avatar : 0);
  }

  @override
  bool operator ==(Object other) =>
      other is LocalProfile && other.name == name && other.avatar == avatar;

  @override
  int get hashCode => Object.hash(name, avatar);
}
