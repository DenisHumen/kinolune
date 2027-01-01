<!-- SPDX-License-Identifier: MPL-2.0 -->
# PLAY-APL-011 — Какой движок играет файл на Apple TV

- Система: tvOS: симулятор (шаги 1–5) и Apple TV 4K с HDR-телевизором (все шаги)
- Сборка: main не старше PR с PLAY-APL-011
- Задача: PLAY-APL-011
- Кто проверяет: —

## Шаги
- [ ] 1. «Движок Kinolune» выключен. В Консоли фильтр `engine-choice`. MKV H.264: `engine: playsEverything`, играет libmpv.
- [ ] 2. HDR10 и Dolby Vision 8.1 в MP4: `engine: systemHdr`, играет AVPlayer.
- [ ] 3. «Движок Kinolune» включён. MKV: `engine: ownEngine`. HDR10 в MP4: `systemHdr`.
- [ ] 4. «Движок Kinolune» включён, разрезанный фильм (CD1, CD2): `engine: splitFilm`, обе части играют подряд.
- [ ] 5. Сериал: серия в MKV, следующая — HDR в MP4. Движок меняется сам, следующая серия играет.
- [ ] 6. Dolby Vision профиля 7 в MP4: «Движок Kinolune» выключен — AVPlayer показывает HDR10; включён — свой движок (до PLAY-APL-007 тоже HDR10).
- [ ] 7. Телевизор переходит в HDR или Dolby Vision в шагах 2 и 6.

## Ожидается
Причина в журнале и движок совпадают с шагом; фильм играет со звуком и субтитрами. Если нет — новая задача `BUG`.

## Результат
Шаги не проверялись. Ночь на 2026-12-24, симулятор Apple TV, общая сборка с другими ветками Apple: прошли автотесты порядка движков и перехода к следующему (`testTheEnginesFollowTheOrderOfTheCore`, `testTheEngineFollowsTheNextEpisode`, `testAFileTheEngineCannotOpenGoesToTheNextOne`). `testTheEngineStaysForTheSameKindOfFile` упал из-за включённой в симуляторе беты, исправлен, повторно не запускался.
