<!-- SPDX-License-Identifier: MPL-2.0 -->

# Скорость CI на PR и токены агентов (CI-014)

> 2026-12-08. Как PR выбирает workflow и тесты — [ci-affected.md](ci-affected.md); локальный цикл —
> [agent-test-loop.md](agent-test-loop.md). Здесь — замеры, что изменено и что осталось.

## Правила для агентов: тесты без лишних токенов

Тесты съедают токены дважды: на ожидание и на чтение вывода. Время агента — на разработку.

1. **Локально — только тесты изменённых файлов.** Один `flutter test test/<файл>_test.dart`, один
   `cargo nextest run -p <крейт> --test <имя>` (или `-E 'test(<часть имени>)'`). Не запускать
   `flutter test` всего пакета, `cargo test --workspace` и `tools/dev/test-affected.sh --full`.
   Широкий прогон делает CI: на PR — затронутое (`flutter_impacted.py`, `rust_impacted.py`), после
   слияния — всё.
2. **Короткий вывод.** Тесты — с `--reporter compact` / `2>&1 | tail -20`; сборки — `| tail`,
   `| grep -E 'error|warning: unused'`. Не печатать логи целиком: при падении — `grep` по имени теста.
3. **CI не опрашивать.** После `git push` и `gh pr ready` агент не ждёт CI, не запускает
   `gh pr checks --watch` и циклы `sleep`. Слияние и разбор падений — у координатора; если CI упал,
   координатор вернёт задачу с номером job.
4. **Не перезапускать CI ради проверки.** `gh workflow run` — только когда это просят или надо
   получить Linux-golden.
5. **Сборки — одна тяжёлая на машину** (правило владельца): сначала отметка на общей доске, `nice`,
   `-j4` на общих машинах.

## Дешёвые проверки на draft-PR (CI-015)

С 2026-12-10 на draft-PR и на каждый push в него идут только дешёвые проверки (секунды на
`ubuntu-latest`): `dco.yml` (DCO sign-off и заголовок PR, ещё и на правку заголовка),
`roadmap.yml`, `hygiene.yml`, `legal.yml` (последние два — по своим `paths`). Устаревший прогон
отменяет группа `concurrency` своего PR. Всё остальное, и проверка `large-pr` в `hygiene.yml`
(он сверяет прогоны тяжёлых workflow), по-прежнему закрыто условием
`github.event.pull_request.draft == false` и идёт на PR, переведённом в «готов», и в ночном
поезде слияния.

С 2026-12-24 (CI-018) проверки каждого из этих workflow и `workflow-lint.yml` идут одной job, шаг за
шагом; упавший шаг не останавливает следующие. Отдельно осталась только `links`: ей нужна сеть.
Причина: у аккаунта 20 облачных раннеров на всё, а мелкая job занимала раннер на 15 с, из них 11 с —
скачивание репозитория. Утром 24.12 в очереди стояло 487 облачных job, 254 из них — эти проверки.
На один push в PR теперь 4 job вместо 12, с правкой workflow — 5 вместо 16.
Новую быструю проверку добавлять шагом в эти job, а не новой job.

## Замеры «до» (2026-12-05 … 12-08, PR и push в `main`)

Источник: `gh run list` и `gh run view --json jobs` по семи тяжёлым workflow (успешные и упавшие
запуски, отменённые не считались). «Минуты раннера» — сумма длительности job; «до конца» — от
создания запуска до конца последнего job (медиана).

| Workflow (PR) | Запусков | Минут раннера | На запуск | До конца, медиана |
|---|---:|---:|---:|---:|
| Server | 23 | 1687 | 73 | 28 мин |
| Flutter | 14 | 1609 | 115 | 25 мин |
| Apple core (macOS) | 10 | 789 | 79 | 42 мин |
| pa_core | 26 | 699 | 27 | 16 мин |
| Rust | 26 | 285 | 11 | 21 мин |
| Flavors | 26 | 185 | 7 | 13 мин |
| Android core | 10 | 123 | 12 | 15 мин |

Самые дорогие job на PR (медиана работы; «старт» — от создания запуска до старта job):

| Job | n | Работа | Старт | Куда уходит время |
|---|---:|---:|---:|---|
| Server: image linux/amd64 | 23 | 27.7 | 0.6 | `docker buildx` собирает FFmpeg из исходников и `pa-server` в Alpine — 20 мин; тесты транскода 7 мин |
| Server: image linux/arm64 | 23 | 16.5 | 0.7 | то же без тестов транскода |
| Flutter: app tests, 6 шардов | 84 | 12.3–12.9 | 3.8 | хук `pa_core` собирает ядро (pa-frb, release) с нуля ≈6 мин в **каждом** шарде, сами тесты ≈6 мин |
| Apple: pa_player_apple example | 10 | 22.5 | 24.0 | ждёт xcframework и libmpv, потом `flutter drive` на симуляторе и macOS |
| pa_core: Android example APK | 26 | 12.9 | 1.2 | APK для всех ABI 8.4 мин + `flutter-action` 3.5 мин |
| Apple: xcframework and XCTest | 10 | 15.7 | 0.3 | сборка всех срезов 8.5 мин |
| Rust: nextest | 26 | 7.4 | 7.1 | очередь общих раннеров ≈ столько же, сколько сами тесты |
| Self-hosted: шаг `subosito/flutter-action` | 6 job | 3.0–3.5 | — | тянет кэш SDK 1.7 ГБ из GitHub, хотя SDK уже лежит на томе раннера |

Кэш Actions: 10.5 ГБ из 10 ГБ лимита (LRU вытесняет). Крупнейшие записи — SDK Flutter: macOS 2.1 ГБ
и **две** копии Linux 1.7 ГБ (вторая — с self-hosted: другой путь tool cache → другая версия
кэша), Gradle ≈4.2 ГБ. Кэша хука `pa_core` (`flutter-hook-pa-frb-*`, пишется только с `main`) в
списке нет: его вытесняют раньше, чем PR успевает прочитать — во всех 14 PR-запусках Flutter
«Cache not found», и каждый шард собирал ядро с нуля.

Как часто PR запускает тяжёлое без нужды:

- Server: из 23 PR-запусков только 7 меняли `server/`, `packaging/server/`, `tools/ffmpeg/`, lock
  или toolchain; остальные 16 (≈70 %) — только крейты ядра, а образы всё равно собирались 44
  минуты раннера.
- Apple core: 7 из 10 PR-запусков меняли только TVApp, libmpv или lock — но всегда шли все шесть
  job на macOS, включая плагин (22 мин) и плеер (12 мин) после ожидания xcframework.
- Flutter: все 14 PR-запусков ушли в полный набор (3 шарда × 2 флейвора) — помощник
  `test/support/test_app.dart` достаёт до 181 файла, а изменения workflow и сгенерированных
  биндингов `pa_core` — глобальные входы. Это правильно, но дорого из-за сборки ядра в шардах.

## Что изменено и ожидаемая экономия

| Изменение | Где | Ожидаемый эффект |
|---|---|---|
| На self-hosted `flutter-action` без кэша GitHub (`cache: runner.environment == 'github-hosted'`): SDK и pub-кэш уже на томе раннера | `flutter.yml` (linux, android), `pa-core.yml` (3 job), `flavors.yml` (android) | −3 мин на каждый такой job (≈6 job на PR с ядром и Flutter; ≈−10…18 мин раннера на PR); −1.7 ГБ в кэше Actions (дубль SDK) |
| На self-hosted в PR `setup-gradle` с `cache-disabled` (Gradle home на томе раннера). `main` кэш Gradle по-прежнему сохраняет: только он пишет его, а читают GitHub-раннеры (Dependabot, форки, `KINOLUNE_SELF_HOSTED` выключен) — без свежего кэша они снова упрутся в HTTP 429 Maven Central (CI-013) | те же три Android-job | без шага восстановления Gradle в PR на self-hosted. На `main` всё как раньше |
| Образы сервера на PR — только если меняются `server/**`, `packaging/server/**`, `tools/ffmpeg/**`, `.dockerignore`, `Cargo.*`, toolchain, сам workflow или крейты, которые проверяют только в контейнере: `crate:pa-discovery` (mDNS), `crate:pa-probe`, `crate:pa-trickplay` с их зависимостями (`meta` → `affected.py match`) | `server.yml` | большинство PR только с крейтами ядра: −44 мин раннера, «до конца» 28 → ~9 мин (бинарники 7 мин + установка). После слияния, по тегу и вручную — как раньше |
| План job для Apple: на PR идут только job, чьи входы менялись (`plan` → `affected.py match`, при ошибке — всё) + ночной полный прогон | `apple-core.yml` | PR только с TVApp: 1 job вместо 6 (≈−65 мин macOS, «до конца» 42 → ~12 мин); PR только с крейтами ядра (кроме `pa-ffi`, `pa-playback`, `pa-player-io`): xcframework и TVApp без плеера и плагина (≈−40 мин) |

Что у PR без входов образа переезжает **на после слияния** (push в `main`): весь job `image` —
`/health` образа (`binary-smoke.sh image`), mDNS из соседнего контейнера (`compose-smoke.sh`,
SRV-020) и тесты `transcode`/`optimize` `pa-server` с нашим FFmpeg в Alpine. Бинарники и установка
(`install-smoke.sh` на systemd-дистрибутивах) на PR идут как раньше, но mDNS из соседнего
контейнера они не проверяют.

GitHub-раннеры (Dependabot, форки, запасной режим) после этого PR не получают свежий кэш SDK
Flutter: `main` идёт на self-hosted и его больше не сохраняет. Им SDK скачивается заново (~1 мин,
без лимитов вроде 429 у Maven Central). Кэш Gradle `main` сохраняет, как раньше.

Что **не** менялось: на push в `main`, в `merge_group`, по расписанию и вручную идёт полный набор;
`apple-core` раньше вообще не шёл после слияния — теперь идёт каждую ночь целиком.

Освобождённые ≈1.7 ГБ кэша и запись Gradle только с GitHub-раннеров должны оставить место для кэша
хука `pa_core`: тогда шард тестов Flutter берёт ядро из кэша `main` и пересобирает только
изменённые крейты (локально хук с тёплым кэшем — 33 с вместо 121 с). Проверить по первым PR после
слияния: в шаге «Restore the core build of the pa_core hook» должно быть «Cache restored».

## Что осталось (не сделано здесь)

- **Сборка ядра в каждом шарде Flutter.** Шесть шардов шесть раз собирают одно и то же ядро.
  Вариант: job «core» на флейвор собирает `.dart_tool/hooks_runner/shared/pa_core/build` и отдаёт
  артефактом; но время «до конца» не уменьшится (6 мин сборки + шарды), а раннер-минут −24 на PR.
  Сначала посмотреть, хватит ли кэша `main` после освобождения места.
- **`pa_core.yml` на каждом push в PR** (`synchronize`, вопрос владельца из #567): 26 PR-запусков
  за три дня, из них Android APK — 13 мин, Linux — 8 мин; ещё 25 запусков отменены на полпути.
- **Android APK трижды**: `pa_core` (example), `flutter.yml` (build smoke), `flavors.yml` (store
  bundle) — на PR с изменениями сборки собирают почти одно и то же.
- **Кэш SDK Flutter на macOS (2.1 ГБ).** Без него macOS-job скачивают SDK (~1 мин), зато 2 ГБ
  кэша освобождаются для Linux.

## Как повторить замер

```sh
gh run list -R DenisHumen/kinolune -w server.yml --created '>=2026-12-05' --limit 100 \
  --json databaseId,event,conclusion,createdAt,updatedAt
gh run view <id> -R DenisHumen/kinolune --json jobs,createdAt   # startedAt/completedAt job и шагов
gh api repos/DenisHumen/kinolune/actions/cache/usage            # занятость кэша
gh cache list -R DenisHumen/kinolune --limit 100 --json key,sizeInBytes,ref,lastAccessedAt
```
