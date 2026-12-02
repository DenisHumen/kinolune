// SPDX-License-Identifier: MPL-2.0
//
// UI-003: widgets take colours only from the design tokens through the
// theme (lib/theme/kinolune_theme.dart: KColors, Theme.of(context)), never
// from literals, so a palette or a theme is changed in one place
// (docs/design/palette-v2.md, «Требование 1»). A literal is `Color(0x…)`,
// `Color.fromARGB`/`fromRGBO` or a named `Colors.*` constant
// (`Colors.transparent` is allowed). lib/theme/ is the only place that
// maps tokens to Flutter.
//
// The literals that were in the app before this rule are listed in
// [_legacy] per file and may only go down: a new literal fails the test,
// and so does a list that is higher than the code (lower the number when
// you replace literals with roles). A colour that is data and not part of
// the palette (a Twitch user's name colour, the black and white of a QR
// code) is marked with `// color-ignore` on its line.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _literal = RegExp(
  r'\bColors\.(?!transparent\b)[a-z]\w*|\bColor\(\s*0x|\bColor\.from(?:ARGB|RGBO)\(',
);

/// Literal colours per file before UI-003; replace them with roles.
const _legacy = <String, int>{
  'lib/app.dart': 1,
  'lib/cast/cast_ui.dart': 1,
  'lib/diagnostics/status_screen.dart': 1,
  'lib/features/twitch/chat/chat_view.dart': 1,
  'lib/features/twitch/chat/name_color.dart': 3,
  'lib/features/twitch/chat/sent_bubble.dart': 3,
  'lib/files/files_screen.dart': 2,
  'lib/library/live_upload_card.dart': 5,
  'lib/library/show_airing.dart': 5,
  'lib/network/network_panel.dart': 3,
  'lib/notices/notice_host.dart': 1,
  'lib/personal/personal_screen.dart': 6,
  'lib/profiles/just_watch_screen.dart': 4,
  'lib/profiles/profile_avatar.dart': 3,
  'lib/review/folder_rules_section.dart': 5,
  'lib/review/review_inbox_screen.dart': 7,
  'lib/screens/about_screen.dart': 1,
  'lib/screens/detail_layout.dart': 8,
  'lib/screens/detail_sections.dart': 11,
  'lib/screens/devices_screen.dart': 1,
  'lib/screens/episode_row.dart': 6,
  'lib/screens/file_browser_screen.dart': 11,
  'lib/screens/home_screen.dart': 5,
  'lib/screens/library_grid_screen.dart': 16,
  'lib/screens/music/music_widgets.dart': 1,
  'lib/screens/music_screen.dart': 2,
  'lib/screens/onboarding_screen.dart': 2,
  'lib/screens/playback.dart': 2,
  'lib/screens/qr_scan_screen.dart': 4,
  'lib/screens/search_screen.dart': 1,
  'lib/screens/show_detail_screen.dart': 4,
  'lib/screens/sources_screen.dart': 1,
  'lib/screens/subtitle_settings_screen.dart': 4,
  'lib/screens/twitch/twitch_archive_library_view.dart': 3,
  'lib/screens/twitch/twitch_archive_screens.dart': 1,
  'lib/screens/twitch/twitch_channel_screen.dart': 1,
  'lib/screens/twitch/twitch_clip.dart': 5,
  'lib/screens/twitch/twitch_embed_desktop.dart': 3,
  'lib/screens/twitch/twitch_embed_screen.dart': 7,
  'lib/screens/twitch/twitch_multiview_screen.dart': 11,
  'lib/screens/twitch/twitch_player_screen.dart': 26,
  'lib/screens/twitch/twitch_record_live.dart': 4,
  'lib/screens/twitch/twitch_widgets.dart': 22,
  'lib/services/local_profile.dart': 8,
  'lib/shell/app_shell.dart': 10,
  'lib/sync/handoff_ui.dart': 5,
  'lib/trailers/trailer_controller.dart': 3,
  'lib/trailers/trailer_platform.dart': 1,
  'lib/widgets/artwork.dart': 8,
  'lib/widgets/error_boundary.dart': 5,
  'lib/widgets/focusable.dart': 7,
  'lib/widgets/qr_code.dart': 2,
  'lib/widgets/settings_tiles.dart': 1,
  'lib/widgets/watched_art.dart': 16,
};

int _count(String source) {
  var n = 0;
  for (final line in source.split('\n')) {
    final t = line.trimLeft();
    if (t.startsWith('//') || line.contains('color-ignore')) continue;
    n += _literal.allMatches(line.split(' //').first).length;
  }
  return n;
}

void main() {
  test('widgets use colour roles, not literal colours', () {
    final found = <String, int>{};
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll(r'\', '/');
      if (path.startsWith('lib/theme/') || path.endsWith('.g.dart')) continue;
      final n = _count(f.readAsStringSync());
      if (n > 0) found[path] = n;
    }
    final more = [
      for (final MapEntry(key: path, value: n) in found.entries)
        if (n > (_legacy[path] ?? 0))
          '$path: $n literal colour(s), allowed ${_legacy[path] ?? 0}',
    ]..sort();
    final stale = [
      for (final MapEntry(key: path, value: n) in _legacy.entries)
        if ((found[path] ?? 0) < n)
          "$path: ${found[path] ?? 0} now — set '$path': ${found[path] ?? 0} "
              'in _legacy (or remove the entry at 0)',
    ]..sort();
    expect(
      more,
      isEmpty,
      reason:
          'Use a colour role from KColors or Theme.of(context) (tokens from '
          'design/tokens) instead of a literal colour.',
    );
    expect(
      stale,
      isEmpty,
      reason: 'The list of legacy literals only goes down.',
    );
  });

  test('the counter sees literals and skips comments and markers', () {
    expect(_count('final a = Color(0xFF000000);'), 1);
    expect(_count('final a = Colors.white70;'), 1);
    expect(_count('final a = Color.fromARGB(1, 2, 3, 4);'), 1);
    expect(_count('final a = Colors.transparent;'), 0);
    expect(_count('final a = KColors.textPrimary;'), 0);
    expect(_count('// Colors.white in a comment'), 0);
    expect(_count('final a = Colors.black; // color-ignore: QR code'), 0);
  });
}
