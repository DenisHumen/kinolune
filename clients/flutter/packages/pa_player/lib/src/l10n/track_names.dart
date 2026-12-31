// SPDX-License-Identifier: MPL-2.0
import '../subtitles/languages.dart';

/// Names of track languages (ISO 639-2/B): English, Russian, Ukrainian.
const Map<String, (String, String, String)> _names = {
  'rus': ('Russian', 'Русский', 'Російська'),
  'eng': ('English', 'Английский', 'Англійська'),
  'ukr': ('Ukrainian', 'Украинский', 'Українська'),
  'bel': ('Belarusian', 'Белорусский', 'Білоруська'),
  'kaz': ('Kazakh', 'Казахский', 'Казахська'),
  'jpn': ('Japanese', 'Японский', 'Японська'),
  'ger': ('German', 'Немецкий', 'Німецька'),
  'fre': ('French', 'Французский', 'Французька'),
  'spa': ('Spanish', 'Испанский', 'Іспанська'),
  'ita': ('Italian', 'Итальянский', 'Італійська'),
  'por': ('Portuguese', 'Португальский', 'Португальська'),
  'chi': ('Chinese', 'Китайский', 'Китайська'),
  'kor': ('Korean', 'Корейский', 'Корейська'),
  'pol': ('Polish', 'Польский', 'Польська'),
  'cze': ('Czech', 'Чешский', 'Чеська'),
  'dut': ('Dutch', 'Нидерландский', 'Нідерландська'),
  'swe': ('Swedish', 'Шведский', 'Шведська'),
  'nor': ('Norwegian', 'Норвежский', 'Норвезька'),
  'dan': ('Danish', 'Датский', 'Данська'),
  'fin': ('Finnish', 'Финский', 'Фінська'),
  'tur': ('Turkish', 'Турецкий', 'Турецька'),
  'ara': ('Arabic', 'Арабский', 'Арабська'),
  'heb': ('Hebrew', 'Иврит', 'Іврит'),
  'hin': ('Hindi', 'Хинди', 'Гінді'),
  'gre': ('Greek', 'Греческий', 'Грецька'),
  'hun': ('Hungarian', 'Венгерский', 'Угорська'),
  'rum': ('Romanian', 'Румынский', 'Румунська'),
  'bul': ('Bulgarian', 'Болгарский', 'Болгарська'),
  'srp': ('Serbian', 'Сербский', 'Сербська'),
  'hrv': ('Croatian', 'Хорватский', 'Хорватська'),
  'tha': ('Thai', 'Тайский', 'Тайська'),
  'vie': ('Vietnamese', 'Вьетнамский', "В'єтнамська"),
  'ind': ('Indonesian', 'Индонезийский', 'Індонезійська'),
};

/// Name of a track's language tag for a reader of [uiLanguage] (`en`, `ru`,
/// `uk`): `rus` → "Русский", `pt-BR` → "Португальский (BR)". An unknown tag
/// is returned as is; null for an empty one and for "undefined" (`und`).
String? trackLanguageName(String? tag, String uiLanguage) {
  final raw = tag?.trim() ?? '';
  if (raw.isEmpty || const {'und', 'mis', 'mul', 'zxx', 'auto'}.contains(raw)) {
    return null;
  }
  final names = _names[normalizeLanguage(raw)];
  if (names == null) return raw;
  final name = switch (uiLanguage) {
    'ru' => names.$2,
    'uk' => names.$3,
    _ => names.$1,
  };
  final region = RegExp(r'[-_]([A-Za-z]{2})$').firstMatch(raw)?.group(1);
  return region == null ? name : '$name (${region.toUpperCase()})';
}

/// The language in the name of a subtitle file: `Film.fr.srt`,
/// `Film.en.forced.srt`. Null when the name tells none.
String? subtitleFileLanguage(String name) {
  final parts = name.split('.');
  // The first part is the film, the last one the kind of the file.
  for (var i = parts.length - 2; i > 0 && i > parts.length - 5; i--) {
    final tag = parts[i];
    if (!RegExp(r'^[a-z]{2,3}([-_][A-Za-z]{2})?$').hasMatch(tag)) continue;
    if (_names.containsKey(normalizeLanguage(tag))) return tag;
  }
  return null;
}

/// The usual name of an FFmpeg codec: `subrip` → "SRT", `eac3` → "E-AC-3".
String? trackCodecName(String? codec) {
  if (codec == null || codec.isEmpty) return null;
  final c = codec.toLowerCase();
  if (c.startsWith('pcm_')) return 'PCM';
  return switch (c) {
    'subrip' || 'srt' => 'SRT',
    'hdmv_pgs_subtitle' || 'pgssub' => 'PGS',
    'dvd_subtitle' || 'dvdsub' || 'vobsub' => 'VobSub',
    'dvb_subtitle' || 'dvbsub' => 'DVB',
    'webvtt' => 'WebVTT',
    'mov_text' => 'MP4',
    'ac3' => 'AC-3',
    'eac3' => 'E-AC-3',
    'truehd' => 'TrueHD',
    'opus' => 'Opus',
    'vorbis' => 'Vorbis',
    _ => c.toUpperCase(),
  };
}

/// The part of a track's title that adds to its language name: a title
/// "English (SDH)" of an English track says "SDH", "Русский" says nothing.
String? trackTitleBeyondLanguage(String? title, String? language) {
  final t = title?.trim() ?? '';
  if (t.isEmpty) return null;
  final lang = normalizeLanguage(language);
  final word = RegExp(r'^\p{L}{4,}', unicode: true).firstMatch(t)?.group(0);
  if (lang == null || word == null || normalizeLanguage(word) != lang) return t;
  var rest = t
      .substring(word.length)
      .replaceFirst(RegExp(r'^[\s\-–—:·,/|]+'), '')
      .trim();
  final wrapped = RegExp(r'^[(\[]([^()\[\]]*)[)\]]$').firstMatch(rest);
  if (wrapped != null) rest = wrapped.group(1)!.trim();
  return rest.isEmpty ? null : rest;
}
