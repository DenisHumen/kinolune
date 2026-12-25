// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaWaiting;

import '../l10n/pa_player_strings.dart';
import '../play_request.dart';
import '../ui/focus_button.dart';
import '../ui/tokens.dart';
import 'languages.dart' show normalizeLanguage, ownLanguageName;

/// Subtitles from the internet (PLAY-008): «Найти субтитры» in the
/// player's subtitle menu. The app implements [SubtitleSearch] (OpenSubtitles
/// and Subdl through the core, PLAY-016) and passes it in
/// [PlayRequest.subtitleSearch]; the player shows the offers of every
/// provider in one list, best first, each with its provider's name, and one
/// tap downloads a subtitle and switches to it.

/// One subtitle the search offers.
@immutable
class SubtitleOffer {
  const SubtitleOffer({
    required this.id,
    required this.release,
    this.provider = 'OpenSubtitles',
    this.language,
    this.downloads = 0,
    this.hashMatch = false,
    this.hearingImpaired = false,
    this.forced = false,
    this.machineTranslated = false,
    this.data,
  });

  /// Identifies the offer in the list.
  final String id;

  /// Release name.
  final String release;

  /// Display name of the service it comes from (`OpenSubtitles`, `SubDL`).
  final String provider;

  /// ISO 639-2/B code (`rus`), or the provider's code; null: unknown.
  final String? language;

  /// Downloads so far.
  final int downloads;

  /// Made for this very file: in sync with it.
  final bool hashMatch;
  final bool hearingImpaired;

  /// Only the foreign-language lines.
  final bool forced;

  /// Machine or AI translation.
  final bool machineTranslated;

  /// What the app needs to download it.
  final Object? data;
}

/// The download quota as last seen.
@immutable
class SubtitleQuota {
  const SubtitleQuota({
    this.remaining,
    this.allowed,
    this.resetsAt,
    this.loggedIn = false,
  });

  /// Downloads left; null: unknown (no account, nothing downloaded yet).
  final int? remaining;

  /// Downloads a day, when known.
  final int? allowed;

  /// When the quota is renewed, when known.
  final DateTime? resetsAt;

  /// The account's quota, not the network address's.
  final bool loggedIn;

  bool get exhausted => remaining != null && remaining! <= 0;
}

/// Why a search or a download gave nothing.
enum SubtitleSearchFailure {
  /// No API key: neither in the build nor the user's own.
  noKey,

  /// The API refused the key.
  keyRejected,

  /// Wrong login or password.
  login,

  /// The download quota is used up.
  quota,

  /// The service is overloaded.
  busy,

  /// No connection.
  network,

  /// Anything else.
  other,
}

/// What a search found.
@immutable
class SubtitleSearchResult {
  const SubtitleSearchResult({
    this.offers = const [],
    this.quota,
    this.failure,
  });

  /// Best first: in sync with the file, the profile's languages, human
  /// translations, downloads.
  final List<SubtitleOffer> offers;
  final SubtitleQuota? quota;
  final SubtitleSearchFailure? failure;
}

/// What a download gave.
@immutable
class SubtitleDownloadResult {
  const SubtitleDownloadResult({
    this.subtitle,
    this.nextToVideo = false,
    this.quota,
    this.failure,
  });

  /// The subtitle to load; null on failure.
  final ExternalSubtitle? subtitle;

  /// Saved next to the video (else in the app's cache).
  final bool nextToVideo;
  final SubtitleQuota? quota;
  final SubtitleSearchFailure? failure;
}

/// Searches and downloads subtitles for the file that plays.
abstract interface class SubtitleSearch {
  /// Offers for the file; [languages]: the profile's subtitle languages
  /// (ISO 639), best first.
  Future<SubtitleSearchResult> search(List<String> languages);

  /// Downloads [offer] (one download of the quota) and keeps it.
  Future<SubtitleDownloadResult> download(SubtitleOffer offer);
}

/// Texts of the subtitle search (en, ru and uk, like [PaPlayerStrings]).
@immutable
class SubtitleSearchStrings {
  const SubtitleSearchStrings._(this.languageCode);

  final String languageCode;

  String _t(String en, String ru, String uk) => switch (languageCode) {
    'ru' => ru,
    'uk' => uk,
    _ => en,
  };

  static SubtitleSearchStrings of(BuildContext context) =>
      SubtitleSearchStrings._(PaPlayerStrings.of(context).languageCode);

  String get findSubtitles =>
      _t('Find subtitles', 'Найти субтитры', 'Знайти субтитри');
  String get searching =>
      _t('Searching for subtitles…', 'Ищем субтитры…', 'Шукаємо субтитри…');
  String get nothingFound => _t(
    'No subtitles found for this file',
    'Субтитров для этого файла не нашлось',
    'Субтитрів для цього файлу не знайшлося',
  );
  String get retry => _t('Try again', 'Повторить', 'Повторити');
  String get downloading => _t('Downloading…', 'Скачиваем…', 'Завантажуємо…');
  String get matchesFile =>
      _t('Made for this file', 'Точно для этого файла', 'Саме для цього файлу');
  String get sdh => _t('SDH', 'для слабослышащих', 'для людей із вадами слуху');
  String get forced => _t('forced', 'только надписи', 'лише написи');
  String get machine =>
      _t('machine translation', 'машинный перевод', 'машинний переклад');

  /// The sources under the list: those of the offers shown, else
  /// OpenSubtitles.
  String poweredBy(Iterable<String> providers) {
    final sites = <String>{for (final p in providers) _sites[p] ?? p};
    return sites.isEmpty ? 'OpenSubtitles.com' : sites.join(' · ');
  }

  static const _sites = {
    'OpenSubtitles': 'OpenSubtitles.com',
    'SubDL': 'SubDL.com',
  };

  String downloads(int n) {
    final s = _thousands(n);
    if (languageCode != 'ru' && languageCode != 'uk') {
      return n == 1 ? '1 download' : '$s downloads';
    }
    final mod10 = n % 10, mod100 = n % 100;
    final word = mod10 == 1 && mod100 != 11
        ? _t('', 'загрузка', 'завантаження')
        : (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14))
        ? _t('', 'загрузки', 'завантаження')
        : _t('', 'загрузок', 'завантажень');
    return '$s $word';
  }

  String _thousands(int n) {
    final digits = n.abs().toString();
    final sep = _t(',', ' ', ' ');
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write(sep);
      out.write(digits[i]);
    }
    return out.toString();
  }

  String _time(DateTime t) {
    final l = t.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)}';
  }

  /// "Осталось скачиваний: 17 из 20"; null when nothing is known.
  String? quota(SubtitleQuota? q) {
    if (q == null || q.remaining == null) return null;
    if (q.exhausted) {
      final at = q.resetsAt;
      if (at == null) {
        return _t(
          'Download limit reached for today',
          'Лимит скачиваний на сегодня исчерпан',
          'Ліміт завантажень на сьогодні вичерпано',
        );
      }
      return _t(
        'Download limit reached until ${_time(at)}',
        'Лимит скачиваний исчерпан до ${_time(at)}',
        'Ліміт завантажень вичерпано до ${_time(at)}',
      );
    }
    final left = q.remaining!;
    final of = q.allowed;
    return of == null
        ? _t(
            'Downloads left: $left',
            'Осталось скачиваний: $left',
            'Залишилося завантажень: $left',
          )
        : _t(
            'Downloads left: $left of $of',
            'Осталось скачиваний: $left из $of',
            'Залишилося завантажень: $left із $of',
          );
  }

  /// Why a search or a download of [provider] failed.
  String failure(
    SubtitleSearchFailure f,
    SubtitleQuota? q, [
    String provider = 'OpenSubtitles',
  ]) => provider == 'OpenSubtitles'
      ? _failure(f, q)
      : _otherFailure(f, q, provider);

  String _otherFailure(
    SubtitleSearchFailure f,
    SubtitleQuota? q,
    String p,
  ) => switch (f) {
    SubtitleSearchFailure.noKey || SubtitleSearchFailure.keyRejected => _t(
      '$p refused the API key. Check it in Settings → Subtitle style.',
      '$p не принял ключ API. Проверьте его в Настройках → «Стиль субтитров».',
      '$p не прийняв ключ API. Перевірте його в Налаштуваннях → «Стиль субтитрів».',
    ),
    SubtitleSearchFailure.quota => _t(
      'The daily $p limit is used up. Try again tomorrow.',
      'Дневной лимит $p исчерпан. Попробуйте завтра.',
      'Денний ліміт $p вичерпано. Спробуйте завтра.',
    ),
    SubtitleSearchFailure.busy => _t(
      '$p is busy. Try again a bit later.',
      '$p перегружен. Попробуйте чуть позже.',
      '$p перевантажений. Спробуйте трохи пізніше.',
    ),
    SubtitleSearchFailure.network => _t(
      'Cannot reach $p',
      'Нет связи с $p',
      'Немає зв’язку з $p',
    ),
    _ => _t(
      'Could not get these subtitles from $p. Pick others.',
      'Не удалось скачать субтитры из $p. Выберите другие.',
      'Не вдалося завантажити субтитри з $p. Виберіть інші.',
    ),
  };

  String _failure(SubtitleSearchFailure f, SubtitleQuota? q) => switch (f) {
    SubtitleSearchFailure.noKey => _t(
      'This build has no OpenSubtitles key. Add your own key in Settings → Subtitle style.',
      'В этой сборке нет ключа OpenSubtitles. Добавьте свой ключ в Настройках → «Стиль субтитров».',
      'У цій збірці немає ключа OpenSubtitles. Додайте свій ключ у Налаштуваннях → «Стиль субтитрів».',
    ),
    SubtitleSearchFailure.keyRejected => _t(
      'OpenSubtitles refused the API key. Check it in Settings → Subtitle style.',
      'OpenSubtitles не принял ключ API. Проверьте его в Настройках → «Стиль субтитров».',
      'OpenSubtitles не прийняв ключ API. Перевірте його в Налаштуваннях → «Стиль субтитрів».',
    ),
    SubtitleSearchFailure.login => _t(
      'Could not sign in to OpenSubtitles: check the login and password in Settings → Subtitle style.',
      'Не удалось войти в OpenSubtitles: проверьте логин и пароль в Настройках → «Стиль субтитров».',
      'Не вдалося увійти в OpenSubtitles: перевірте логін і пароль у Налаштуваннях → «Стиль субтитрів».',
    ),
    SubtitleSearchFailure.quota =>
      quota(q) ??
          _t(
            'Download limit reached for today',
            'Лимит скачиваний на сегодня исчерпан',
            'Ліміт завантажень на сьогодні вичерпано',
          ),
    SubtitleSearchFailure.busy => _t(
      'OpenSubtitles is busy. Try again a bit later.',
      'OpenSubtitles перегружен. Попробуйте чуть позже.',
      'OpenSubtitles перевантажений. Спробуйте трохи пізніше.',
    ),
    SubtitleSearchFailure.network => _t(
      'Cannot reach OpenSubtitles',
      'Нет связи с OpenSubtitles',
      'Немає зв’язку з OpenSubtitles',
    ),
    SubtitleSearchFailure.other => _t(
      'OpenSubtitles answered with an error',
      'OpenSubtitles ответил ошибкой',
      'OpenSubtitles відповів помилкою',
    ),
  };

  /// Name of a language code; the code itself if unknown.
  String language(String? code) {
    if (code == null || code.isEmpty) {
      return _t('Unknown language', 'Язык неизвестен', 'Мова невідома');
    }
    // Its own name, like the tracks of the panel.
    return normalizeLanguage(code) == null
        ? code.toUpperCase()
        : ownLanguageName(code);
  }
}

/// The «Найти субтитры» panel: searches on open, lists the offers best
/// first with the quota above them; a tap downloads the offer and hands it
/// to [onDownloaded] (the player loads and selects it).
class SubtitleSearchView extends StatefulWidget {
  const SubtitleSearchView({
    super.key,
    required this.search,
    required this.languages,
    required this.onDownloaded,
  });

  final SubtitleSearch search;

  /// The profile's subtitle languages, best first.
  final List<String> languages;

  /// A subtitle was downloaded; the panel is done.
  final Future<void> Function(ExternalSubtitle subtitle) onDownloaded;

  @override
  State<SubtitleSearchView> createState() => _SubtitleSearchViewState();
}

class _SubtitleSearchViewState extends State<SubtitleSearchView> {
  SubtitleSearchResult? _result;
  SubtitleQuota? _quota;
  SubtitleSearchFailure? _downloadFailure;
  String _failedProvider = 'OpenSubtitles';
  String? _downloading;
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _searching = true;
      _downloadFailure = null;
    });
    SubtitleSearchResult r;
    try {
      r = await widget.search.search(widget.languages);
    } catch (_) {
      r = const SubtitleSearchResult(failure: SubtitleSearchFailure.other);
    }
    if (!mounted) return;
    setState(() {
      _searching = false;
      _result = r;
      _quota = r.quota ?? _quota;
    });
  }

  Future<void> _download(SubtitleOffer offer) async {
    if (_downloading != null) return;
    setState(() {
      _downloading = offer.id;
      _downloadFailure = null;
    });
    SubtitleDownloadResult r;
    try {
      r = await widget.search.download(offer);
    } catch (_) {
      r = const SubtitleDownloadResult(failure: SubtitleSearchFailure.other);
    }
    if (!mounted) return;
    setState(() {
      _downloading = null;
      _quota = r.quota ?? _quota;
      _downloadFailure = r.subtitle == null
          ? (r.failure ?? SubtitleSearchFailure.other)
          : null;
      _failedProvider = offer.provider;
    });
    final sub = r.subtitle;
    if (sub != null) await widget.onDownloaded(sub);
  }

  /// The language and what kind of subtitle it is: the row's title.
  String _title(SubtitleOffer o, SubtitleSearchStrings s) => [
    s.language(o.language),
    if (o.hashMatch) s.matchesFile,
    if (o.forced) s.forced,
    if (o.hearingImpaired) s.sdh,
    if (o.machineTranslated) s.machine,
  ].join(' · ');

  /// Release, downloads (when known) and the provider: the row's second
  /// line.
  String _details(SubtitleOffer o, SubtitleSearchStrings s) => [
    if (o.release.isNotEmpty) o.release,
    if (o.downloads > 0) s.downloads(o.downloads),
    o.provider,
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final s = SubtitleSearchStrings.of(context);
    final r = _result;
    final quota = s.quota(_quota);
    final children = <Widget>[
      if (quota != null)
        _Note(
          key: const ValueKey('subsearch-quota'),
          text: quota,
          warn: _quota?.exhausted ?? false,
        ),
      if (_downloadFailure != null)
        _Note(
          key: const ValueKey('subsearch-download-failure'),
          text: s.failure(_downloadFailure!, _quota, _failedProvider),
          warn: true,
        ),
    ];
    if (_searching || r == null) {
      children.add(
        Column(
          key: const ValueKey('subsearch-loading'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Note(text: s.searching),
            PaWaiting(
              label: s.searching,
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_OfferShape(.52), _OfferShape(.7), _OfferShape(.44)],
              ),
            ),
          ],
        ),
      );
    } else if (r.failure != null) {
      children
        ..add(
          _Note(
            key: const ValueKey('subsearch-failure'),
            text: s.failure(r.failure!, _quota),
            warn: true,
          ),
        )
        ..add(
          FocusListRow(
            key: const ValueKey('subsearch-retry'),
            title: s.retry,
            leading: const Icon(Icons.refresh_rounded),
            autofocus: true,
            onPressed: _run,
          ),
        );
    } else if (r.offers.isEmpty) {
      children
        ..add(
          _Note(key: const ValueKey('subsearch-empty'), text: s.nothingFound),
        )
        ..add(
          FocusListRow(
            key: const ValueKey('subsearch-retry'),
            title: s.retry,
            leading: const Icon(Icons.refresh_rounded),
            autofocus: true,
            onPressed: _run,
          ),
        );
    } else {
      for (var i = 0; i < r.offers.length; i++) {
        final o = r.offers[i];
        final busy = _downloading == o.id;
        children.add(
          FocusListRow(
            key: ValueKey('subsearch-offer-${o.id}'),
            title: _title(o, s),
            subtitle: busy ? s.downloading : _details(o, s),
            autofocus: i == 0,
            leading: Icon(
              o.hashMatch ? Icons.verified_rounded : Icons.subtitles_rounded,
            ),
            trailing: busy
                ? const SizedBox.square(
                    dimension: 22,
                    child: PaMoonRing(busy: true, inset: 1.5, scale: .7),
                  )
                : const Icon(Icons.download_rounded),
            onPressed: _downloading == null ? () => _download(o) : null,
          ),
        );
      }
    }
    children.add(
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        child: Text(
          s.poweredBy(r?.offers.map((o) => o.provider) ?? const []),
          style: TextStyle(color: PaTokens.textSecondary, fontSize: 12),
        ),
      ),
    );
    // As tall as the offers, up to the room there is.
    return ListView(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      children: children,
    );
  }
}

/// The place of an offer while the search runs: its sign, its title as long
/// as [share] of the row, its second line.
class _OfferShape extends StatelessWidget {
  const _OfferShape(this.share);

  final double share;

  @override
  Widget build(BuildContext context) {
    Widget bar(double share, double height) => FractionallySizedBox(
      widthFactor: share,
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: PaTokens.text.withValues(alpha: .16),
          borderRadius: BorderRadius.circular(height / 2),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: PaTokens.text.withValues(alpha: .16),
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                bar(share, 13),
                const SizedBox(height: 8),
                bar(share + .2, 10),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({super.key, required this.text, this.warn = false});
  final String text;
  final bool warn;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    child: Text(
      text,
      style: TextStyle(
        color: warn ? const Color(0xFFFFB4A8) : PaTokens.textSecondary,
        fontSize: 14,
      ),
    ),
  );
}
