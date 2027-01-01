// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/widgets.dart';

import '../l10n/pa_player_strings.dart';

/// Texts of the player bar (DSN-047), in the languages and the locale of
/// [PaPlayerStrings].
@immutable
class PlayerBarStrings {
  const PlayerBarStrings._(this.languageCode);

  /// `en`, `ru` or `uk`.
  final String languageCode;

  static PlayerBarStrings of(BuildContext context) =>
      PlayerBarStrings._(PaPlayerStrings.of(context).languageCode);

  static const en = PlayerBarStrings._('en');
  static const russian = PlayerBarStrings._('ru');
  static const ukrainian = PlayerBarStrings._('uk');

  String _t(String en, String ru, String uk) => switch (languageCode) {
    'ru' => ru,
    'uk' => uk,
    _ => en,
  };

  String get settings =>
      _t('Playback settings', 'Настройки просмотра', 'Налаштування перегляду');
  String get previousChapter =>
      _t('Previous chapter', 'Предыдущая глава', 'Попередній розділ');
  String get nextChapter =>
      _t('Next chapter', 'Следующая глава', 'Наступний розділ');
  String get fromStart => _t('From the start', 'С начала', 'З початку');
  String get waitingForNetwork =>
      _t('Waiting for the network', 'Ждём сеть', 'Чекаємо на мережу');
  String get skip => _t('Skip', 'Пропустить', 'Пропустити');

  /// Turns the film on its side and back on a phone.
  String get rotate => _t('Rotate', 'Повернуть', 'Повернути');
  String get notSubtitles => _t(
    'Not a subtitle file',
    'Это не файл субтитров',
    'Це не файл субтитрів',
  );
  String get fileNotOpened =>
      _t('The file did not open', 'Файл не открылся', 'Файл не відкрився');
  String get more => _t('More', 'Ещё', 'Ще');

  /// A delay in few characters: "+0.3 s".
  String shift(Duration d, {int digits = 1}) {
    final seconds = (d.inMilliseconds.abs() / 1000).toStringAsFixed(digits);
    final sign = d == Duration.zero
        ? ''
        : d.isNegative
        ? '−'
        : '+';
    return languageCode == 'en'
        ? '$sign$seconds s'
        : '$sign${seconds.replaceAll('.', ',')} с';
  }

  String get mute => _t('Mute (M)', 'Без звука (M)', 'Без звуку (M)');
  String get unmute =>
      _t('Turn the sound on (M)', 'Включить звук (M)', 'Увімкнути звук (M)');
  String get pictureInPictureFailed => _t(
    'Picture in picture did not open',
    'Картинка в картинке не открылась',
    'Картинка в картинці не відкрилася',
  );
  String endsAt(String time) =>
      _t('Ends at $time', 'Закончится в $time', 'Закінчиться о $time');
}
