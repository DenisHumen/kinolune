<!-- SPDX-License-Identifier: MPL-2.0 -->

# AGENTS.md — `clients/flutter/` (Flutter-приложение)

Общие правила — в корневом [AGENTS.md](../../AGENTS.md).

- **Что здесь:** приложение для Android, Android TV, iOS, iPadOS, macOS, Windows, Linux (ADR-0002) и его пакеты в `packages/`. Для релиза 0.1 раскладка и API зафиксированы в [docs/dev/release-0.1-contract.md](../../docs/dev/release-0.1-contract.md): приложение `app/`, пакеты `packages/pa_library/` (чистый Dart), `packages/pa_player/` (media_kit, ADR-0012). Владельцы — по таблице контракта и ROADMAP §0.4.
- **Флейворы** `store` и `full` (ADR-0007, CORE-013, [docs/dev/flavors.md](../../docs/dev/flavors.md)): Dart — `--dart-define=KINOLUNE_FLAVOR=store|full` (`lib/flavor.dart`), Rust-ядро — переменная окружения `CARGO_KINOLUNE_FLAVOR=store|full` для хука `pa_core`. Задавайте обе одинаково; по умолчанию обе `store`. Проверяйте оба флейвора.
- **Инструменты:** Flutter stable (версию закрепит REPO-008, `.config/mise.toml`); для Android — Android SDK и JDK; для Linux — `clang`, `cmake`, `ninja`, `pkg-config`, `libgtk-3-dev`, для media_kit — `libmpv-dev` или наш libmpv (`app/tool/native_libs.sh`, см. ниже).

## Сборка и тесты

Каждый пакет и приложение — отдельный Dart-проект; команды выполняются в его каталоге:

```bash
cd clients/flutter/packages/pa_library && dart pub get && dart analyze && dart test
cd clients/flutter/packages/pa_player  && flutter pub get && flutter analyze && flutter test
cd clients/flutter/app                 && flutter pub get && flutter analyze && flutter test
dart format --output=none --set-exit-if-changed .
CARGO_KINOLUNE_FLAVOR=full flutter build linux --dart-define=KINOLUNE_FLAVOR=full   # из clients/flutter/app
CARGO_KINOLUNE_FLAVOR=full flutter build apk --debug --dart-define=KINOLUNE_FLAVOR=full
```

Golden-тесты: эталоны обновлять только осознанно и только через `tools/qa/goldens/run.sh <тест>` (Docker, как в CI; `--check` — сравнить), diff приложить к PR.

Производительность (QA-006): `app/tool/perf_bench.sh linux|android` — сценарии в profile-режиме, холодный старт и сравнение с `app/perf/baseline/*.json` (регрессия больше 20 % помечается); Android — только эмулятор. Подробности и замеры — [docs/dev/performance.md](../../docs/dev/performance.md).

### iOS и iPadOS (UI-038)

Раннер — `app/ios` (bundle id `app.kinolune`, iPhone и iPad, iOS 15+). Ядро `pa_frb` собирает хук native assets; цели iOS перечислены в `core/crates/pa-frb/rust-toolchain.toml`.

```bash
node design/scripts/fonts-fetch.mjs                     # из корня: шрифты для pubspec (иначе «unable to locate asset entry»)
cd clients/flutter/app
CARGO_KINOLUNE_FLAVOR=full flutter build ios --simulator --debug --dart-define=KINOLUNE_FLAVOR=full
CARGO_KINOLUNE_FLAVOR=full flutter build ios --debug --no-codesign --dart-define=KINOLUNE_FLAVOR=full   # как в CI
xcrun simctl install booted build/ios/iphonesimulator/Runner.app && xcrun simctl launch booted app.kinolune
xcrun simctl openurl booted "kinolune://search?q=test"
```

- Если репозиторий лежит в папке, которую синхронизирует iCloud (например, «Рабочий стол»), `codesign` падает с «resource fork, Finder information, or similar detritus not allowed»: iCloud ставит расширенные атрибуты на `build/`. Обход — сделать `app/build` ссылкой на папку вне iCloud (`ln -s /tmp/kinolune-ios-build build`).
- Рабочую базу в симулятор — только копией: `sqlite3 <база> ".backup '<контейнер>/Library/Application Support/kinolune-core.db'"`, где контейнер — `xcrun simctl get_app_container booted app.kinolune data`.
- Виджеты домашнего экрана (UI-040) и островок (UI-050) — один extension `ios/RemoteActivity`. App Group `group.app.kinolune` (`Runner/Runner.entitlements` у приложения, там же CarPlay; `Runner/AppGroup.entitlements` у виджетов) подключён только для симулятора; сборка для устройства идёт без него до подписи (PKG-012, ADR-NNNN).
- Виджет на Mac (UI-078) — extension `macos/ContinueWidget` с исходниками из `ios/RemoteActivity`: снимок лежит в папке приложения, без App Group. Меню значка (Dock, быстрые действия iPhone) — `lib/platform/system_shortcuts.dart`.
- Тесты Swift — `RunnerTests`, в CI не идут: `xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner -destination 'id=<симулятор>' -only-testing:RunnerTests ARCHS=arm64`.
- Siri, «Команды» и Spotlight (UI-077, ADR-NNNN) — общий код iOS и macOS в `app/darwin/SystemIndex`, его тесты — `app/darwin/RunnerTests` в `RunnerTests` обоих проектов. Новый файл добавлять в оба `project.pbxproj`; фраза Siri — ключ во всех трёх `AppShortcuts.strings`.
- Handoff Apple (UI-082, ADR-NNNN) — `app/darwin/Handoff` и `app/lib/platform/title_handoff.dart`; не путать с `HandoffController` семьи (SYNC-003). Нужен один Team ID на обоих устройствах: в симуляторе и ad-hoc сборке не проверить.
- Плееру нужна наша libmpv: `app/tool/native_libs.sh prebuilt ios-arm64 ios-sim-arm64`, затем `packaging/app/ios/mpv-frameworks.sh` (команды — [docs/dev/setup.md](../../docs/dev/setup.md)). Без неё приложение собирается, но «Смотреть» говорит, что воспроизведение недоступно. Секреты ядра и приложения на iOS хранятся в Keychain (`ios/Runner/KeychainSecrets.swift`, каналы `pa_platform_secrets` и `app.kinolune/secure_store`). На запертом iPhone чтение может не удаться: `SecureStoreException` — «сейчас нельзя», а не «секрета нет» (BUG-259).
- Папка приложения появляется в «Файлах» (`UIFileSharingEnabled`), только когда в `Documents` что-то лежит (BUG-096).

### Нативные LGPL-библиотеки (libmpv, libsmb2) для локальных сборок

APK без нашего `libmpv.so` в `jniLibs` закрывается при старте (плагин media_kit грузит его сразу), без `libsmb2.so` не работают SMB-источники. В git этих библиотек нет; релиз собирает их в CI (`release-app.yml`). Для локальной или отладочной сборки их кладёт `app/tool/native_libs.sh`:

```bash
clients/flutter/app/tool/native_libs.sh fetch     # свежие CI-артефакты libmpv-* и libsmb2-* с main (нужен gh auth)
clients/flutter/app/tool/native_libs.sh prebuilt <цель>…   # только libmpv, из выпуска prebuilt: без входа в GitHub и без срока; также macos-*, ios-*, windows-x86_64
clients/flutter/app/tool/native_libs.sh build     # или собрать из tools/mpv и tools/libsmb2 (Docker; libmpv — около часа на таргет)
clients/flutter/app/tool/native_libs.sh status    # что лежит в кэше (~/.cache/kinolune-native) и в jniLibs
cd clients/flutter/app && flutter build apk --debug
```

Артефакты CI живут 7 дней; если их нет, `fetch` подскажет запустить `gh workflow run libmpv.yml` и `gh workflow run libsmb2.yml` на `main`. Linux: `eval "$(app/tool/native_libs.sh env)"` перед `flutter run -d linux` — сборка возьмёт наш libmpv вместо `libmpv-dev`, ядро — наш libsmb2 (`PA_SMB2_LIB`); `native_libs.sh install --linux-bundle build/linux/x64/release/bundle` кладёт обе библиотеки в собранный бандл, как `packaging/app/linux/package.sh`.

## Правила области

- В каждом `.dart`, `.kt`, `.cc` первой строкой SPDX-заголовок (`// SPDX-License-Identifier: MPL-2.0`). Сгенерированные Flutter-файлы платформ (registrant, шаблоны `flutter create`, иконки по умолчанию) описываются в [REUSE.toml](../../REUSE.toml).
- Горячие файлы (ROADMAP §0.5): `pubspec.yaml` — зависимости по алфавиту, одна строка; роутер — одна строка на фичу (`routes.dart`); `.arb` — ключи с префиксом фичи, только добавление, на место по алфавиту (`tools/dev/sort-shared-files --fix` из корня репозитория; CI проверяет порядок).
- Зависимости pub — только с совместимой лицензией; плееры — только LGPL-сборки libmpv/FFmpeg.
- Строки UI — через l10n (русский и английский), без хардкода (UI-020):
  - тексты — в `app/lib/l10n/app_en.arb` (шаблон, с описаниями и плейсхолдерами) и `app_ru.arb`; ключ начинается с префикса фичи (`settings…`, `music…`); в виджетах — `context.l10n.ключ` (`lib/l10n/l10n.dart`);
  - множественное число — ICU `plural`; в русском обязательны формы `one`, `few`, `many`, `other`;
  - Dart-код генерируется `flutter pub get` (`generate: true`, `l10n.yaml`) и не коммитится;
  - после правки `app_en.arb` выполнить `dart run tool/pseudo_l10n.dart` (псевдолокаль `en-XA`, доступна в настройках отладочной сборки);
  - `test/l10n_test.dart` падает на непереведённом ключе, устаревшей псевдолокали и захардкоженной строке в `lib/` (непереводимый литерал — пометка `// l10n-ignore`); `test/l10n_layout_<локаль>_test.dart` (проверки в `test/support/l10n_layout_screens.dart`) проверяют вёрстку экранов на ru, uk и en-XA без переполнений; `test/text_scale_<локаль>_<группа>_test.dart` (проверки в `test/support/text_scale_screens.dart`) — крупный шрифт. Большие наборы разбиты на файлы, чтобы `flutter test` раздавал их разным воркерам; `test/split_suites_test.dart` следит, что разбиение ничего не теряет.
