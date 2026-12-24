// SPDX-License-Identifier: MPL-2.0

// BUG-265: the encoding of subtitle files. Old Russian files are in
// Windows-1251, and our libmpv has nothing that recognises it (no uchardet):
// it takes them for broken UTF-8. Such a file goes to mpv as a copy in
// UTF-8. The same rules are in `SubtitleText.swift` of AlphaPlayerKit.

import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart' show debugPrint;

/// Windows-1251 from 0x80 to 0xBF; the Russian alphabet follows. 0x98 is not
/// a character.
const _cp1251 =
    'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—\ufffd™љ›њќћџ'
    '\u00a0ЎўЈ¤Ґ¦§Ё©Є«¬\u00ad®Ї°±Ііґµ¶·ё№є»јЅѕї';

/// Windows-1252 from 0x80 to 0x9F; the rest is Latin-1.
const _cp1252 =
    '€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f'
    '\u0090‘’“”•–—˜™š›œ\u009džŸ';

/// Ў ў Ґ Ё Є Ї І і ґ ё є ї, which stand apart from the alphabet.
const _apart = {
  0xA1, 0xA2, 0xA5, 0xA8, 0xAA, 0xAF, //
  0xB2, 0xB3, 0xB4, 0xB8, 0xBA, 0xBF,
};

bool _startsWith(List<int> bytes, List<int> mark) {
  if (bytes.length < mark.length) return false;
  for (var i = 0; i < mark.length; i++) {
    if (bytes[i] != mark[i]) return false;
  }
  return true;
}

/// The text of a subtitle file that is not in UTF-8: UTF-16 with a byte
/// order mark, Windows-1251 when the letters look Cyrillic, else
/// Windows-1252. Null for a file in UTF-8, which mpv reads itself.
String? recodedSubtitle(List<int> bytes) {
  if (_startsWith(bytes, const [0xFF, 0xFE])) return _utf16(bytes, 0, 1);
  if (_startsWith(bytes, const [0xFE, 0xFF])) return _utf16(bytes, 1, 0);
  if (_isUtf8(bytes)) return null;
  return String.fromCharCodes(
    _isCyrillic(bytes)
        ? bytes.map(
            (b) => b < 0x80
                ? b
                : b < 0xC0
                ? _cp1251.codeUnitAt(b - 0x80)
                : 0x410 + b - 0xC0,
          )
        : bytes.map(
            (b) => b < 0x80 || b > 0x9F ? b : _cp1252.codeUnitAt(b - 0x80),
          ),
  );
}

String _utf16(List<int> bytes, int low, int high) => String.fromCharCodes([
  for (var i = 2; i + 1 < bytes.length; i += 2)
    bytes[i + high] << 8 | bytes[i + low],
]);

/// Whether the characters beyond ASCII are UTF-8, all or most of them: a
/// file with a few damaged ones is still UTF-8.
bool _isUtf8(List<int> bytes) {
  var good = 0;
  var bad = 0;
  var i = 0;
  while (i < bytes.length) {
    final b = bytes[i];
    if (b < 0x80) {
      i++;
      continue;
    }
    final tail = switch (b) {
      >= 0xC2 && <= 0xDF => 1,
      >= 0xE0 && <= 0xEF => 2,
      >= 0xF0 && <= 0xF4 => 3,
      _ => 0,
    };
    var whole = tail > 0 && i + tail < bytes.length;
    for (var k = 1; whole && k <= tail; k++) {
      whole = bytes[i + k] & 0xC0 == 0x80;
    }
    if (whole) {
      good++;
      i += tail + 1;
    } else {
      bad++;
      i++;
    }
  }
  return bad == 0 || good > bad;
}

/// Cyrillic words are runs of bytes from 0xC0 up; in a Latin text such a
/// byte is an accented letter between ASCII ones, seldom two in a row
/// («größer», «ação»). The ASCII around, such as the headers and tags of an
/// ASS file, says nothing.
bool _isCyrillic(List<int> bytes) {
  var letters = 0;
  var inWords = 0;
  var run = 0;
  var runLetters = 0;
  void endRun() {
    letters += runLetters;
    if (run >= 3) inWords += runLetters;
    run = runLetters = 0;
  }

  for (final b in bytes) {
    if (b >= 0xC0) {
      run++;
      runLetters++;
    } else if (_apart.contains(b)) {
      run++;
    } else if (run > 0) {
      endRun();
    }
  }
  endRun();
  return inWords > 0 && inWords * 4 >= letters;
}

/// UTF-8 copies of the subtitle files of one film, in the temporary folder.
class SubtitleCopies {
  final List<Directory> _folders = [];
  bool _cleared = false;

  static final _text = RegExp(r'\.(srt|vtt|ass|ssa)$', caseSensitive: false);

  /// What to give mpv for the subtitle file [uri], a path or a URL: [uri]
  /// itself, or the path of a copy when the file is not in UTF-8. The
  /// address of a server may lack the extension: then [title], the name of
  /// the file, has it. A file that cannot be read is left to mpv.
  Future<String> readable(String uri, {String? title}) async {
    final link = uri.contains('://') ? Uri.tryParse(uri) : null;
    if (link == null && uri.contains('://')) return uri;
    try {
      final path = link == null
          ? uri
          : link.isScheme('file')
          ? link.toFilePath()
          : null;
      final names = [
        path?.split(RegExp(r'[/\\]')).last ??
            link!.pathSegments.lastOrNull ??
            '',
        title ?? '',
      ];
      final name = names.where(_text.hasMatch).firstOrNull;
      if (name == null) return uri;
      final List<int> bytes;
      if (path != null) {
        bytes = await File(path).readAsBytes();
      } else if (link!.isScheme('http') || link.isScheme('https')) {
        bytes = await _download(link).timeout(const Duration(seconds: 20));
      } else {
        return uri;
      }
      final text = recodedSubtitle(bytes);
      if (text == null) return uri;
      final folder = await Directory.systemTemp.createTemp(
        'kinolune-subtitles-',
      );
      _folders.add(folder);
      if (_cleared) {
        await clear();
        return uri;
      }
      final copy = File(
        '${folder.path}${Platform.pathSeparator}'
        '${name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_')}',
      );
      await copy.writeAsString(text, flush: true);
      return copy.path;
    } catch (e) {
      // Only the kind: the text of the error may hold an address with a token.
      debugPrint('pa_player: subtitle encoding unknown: ${e.runtimeType}');
      return uri;
    }
  }

  static Future<List<int>> _download(Uri url) async {
    final client = HttpClient();
    try {
      final response = await (await client.getUrl(url)).close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('status ${response.statusCode}');
      }
      final bytes = BytesBuilder(copy: false);
      await response.forEach(bytes.add);
      return bytes.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  /// Deletes the copies and makes no new ones.
  Future<void> clear() async {
    _cleared = true;
    final folders = [..._folders];
    _folders.clear();
    for (final folder in folders) {
      try {
        await folder.delete(recursive: true);
      } on FileSystemException {
        // Windows, while mpv still has it open: the system cleans up.
      }
    }
  }
}
