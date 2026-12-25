<!-- SPDX-License-Identifier: MPL-2.0 -->

# AGENTS.md — `clients/apple/` (Swift)

Общие правила — в корневом [AGENTS.md](../../AGENTS.md).

- **Что здесь:** Swift-пакеты и приложения: `AlphaPlayerKit/` (плеер, PLAY-APL), `TVApp/` (tvOS на SwiftUI, TV), `WatchApp/` (медиатека, пульт и виджет на Apple Watch, EXT-002, EXT-005, EXT-003), `AudioKit/` (музыка, модуль `AlphaAudioKit`, MUS-016), CarPlay. Ядро подключается как SwiftPM-пакет `PACore` (xcframework из `tools/bindings/`, CORE-003). Решения: ADR-0002, ADR-0003.
- **Нужна macOS** с Xcode (версия закрепляется в `.config/xcode-version`, REPO-008). На Linux эти цели не собираются — не пытайтесь, отметьте в PR как непроверенное.

## Сборка и тесты

```bash
# Rust-ядро в xcframework (после CORE-003)
tools/bindings/build-xcframework.sh

# Swift-пакет AlphaPlayerKit (PLAY-APL-001): медиа для тестов, XCTest на симуляторе, проверка LGPL
just apple player-fixtures && just apple player-qa-media
just apple player-test ios        # ios | tvos | macos
just apple player-test-linux      # без Mac: те же тесты с libmpv дистрибутива в Docker (не замена Apple CI)

# Swift-пакет AlphaAudioKit (MUS-016): музыка в аудиорежиме libmpv, gapless по сэмплам
just apple audio-test             # macOS: XCTest + проверка LGPL
just apple audio-test-linux       # без Mac: libmpv дистрибутива в Docker (не замена Apple CI)

# tvOS-приложение (TV-001): проект генерирует XcodeGen из project.yml (ADR-0023)
just apple tv-core       # tools/bindings/build-xcframework.sh tvos tvos-sim
just apple tv-test       # xcodegen generate + xcodebuild test (unit + UI)

# Apple Watch (EXT-002, EXT-005): подробности и -WatchFixture — WatchApp/README.md
just apple watch-test       # протокол и состояние, swift test на Mac
just apple watch-build      # сборка для симулятора часов без подписи
just apple watch-app-test   # строки, навигация и списки: тесты в приложении на симуляторе часов
```

- `TVApp.xcodeproj` и `WatchApp.xcodeproj` не коммитим: правки проекта — только в `project.yml`.
- `WatchWire.swift` и `WatchLibraryWire.swift` из `WatchApp/WatchRemoteKit/Sources/WatchRemoteKit/` компилируются и в iPhone-приложение (Runner), поэтому импортируют только Foundation. Менять вместе с `clients/flutter/app/lib/remote/watch_remote.dart`, `watch_library.dart` и [контрактом](../../docs/design/watch/contract.md).
- Библиотека tvOS (TV-007) — база ядра `kinolune-core.db` в `<контейнер>/Library/Application Support/Kinolune/`, читается через `CoreLibraryBrowser` из `pa-ffi`. UI-тесты идут на выдуманной библиотеке (аргумент запуска `-fixture-library`, пустая — `-fixture-library-empty`). Проверка на своей библиотеке: положить копию базы (`sqlite3 <база> ".backup '<контейнер>/Library/Application Support/Kinolune/kinolune-core.db'"`, контейнер — `xcrun simctl get_app_container <симулятор> app.kinolune.tv data`; рабочую базу не трогать, только копию) и пройти экраны пультом: `TEST_RUNNER_TV_WALKTHROUGH_DIR=<папка> xcodebuild test … -only-testing:TVAppUITests/TVWalkthroughUITests` — снимки всех экранов окажутся в папке.
- Профили tvOS (TV-011, ADR-0229) — у того же `CoreLibraryBrowser` (`profiles`, `switch_profile`, `verify_parent_pin`, `status`…): правила решает ядро, приложение только спрашивает PIN в нужном порядке. UI-тесты PIN-сценариев (`ProfileUITests`) — на выдуманной семье `FixtureProfiles`: аргументы `-fixture-library -fixture-profiles` (родитель с PIN `1234`, гость без PIN, детский профиль), `-fixture-kid-active` — детский активен при запуске, `-fixture-app-lock` — включён App Lock. На фикстуре настройки приложения (`UserDefaults`) каждый запуск чистые.
- Плеер tvOS (TV-009, ADR-0231) — `TVApp/Sources/Player`: `PlayerModel` (логика пульта, прогресс), `PlayerView`/`PlayerPanel` (OSD в стиле редизайна v2, цвета — `RedesignPalette` из `design/tokens/palettes/*.tokens.json`), движок — `MPVEngine` из `AlphaPlayerKit` (на устройстве — Metal/`gpu-next`; в симуляторе tvOS нет устройства Vulkan для MoltenVK, поэтому там программный вывод `MPVSampleBufferRenderer`; нужны xcframework в `MPVLGPL/Frameworks`: `MPVLGPL/scripts/make-xcframeworks.sh` из `tools/mpv` или артефакта CI `libmpv-tvos-sim-arm64`/`libmpv-tvos-arm64`). Файлы источников ядро отдаёт через свой прокси (`play_target`, `check_play`, `save_progress` у `CoreLibraryBrowser`); SMB требует `smb2.framework` — `tools/libsmb2/build.sh tvos-sim-arm64` (или `tvos-arm64`), скрипт сборки TVApp встраивает его сам. UI-тесты плеера (`PlayerUITests`) — на фикстуре: с `TEST_RUNNER_PA_PLAYER_CLIP=<файл>` (`TVApp/scripts/make-player-clip.sh`) играет настоящий libmpv, без него — имитация движка; клип `.mp4` (H.264, AAC) играет AVPlayer (PLAY-APL-002); `-fixture-source-password` — сценарий окна пароля.
- Демо tvOS (PKG-013) — `TVApp/Sources/Library/DemoLibrary.swift`: ролики из `clients/flutter/app/assets/demo-clips`, их готовит `tools/demo/clips.py fetch`; без ролика кнопки нет. UI-тест: `-fixture-library-empty -fixture-demo-clip`.
- Top Shelf (TV-010) — расширение `TVApp/TopShelf` читает снимок, который приложение (`Sources/TopShelf`) пишет в App Group `group.app.kinolune.tv`; общий код — `TVApp/Shared`, ядро в расширение не линковать. Правила, что не должно попасть на главный экран, — `TopShelfPublisher.mayShow` и `TopShelfTests`. Посмотреть в симуляторе: запустить с `-fixture-library`, выйти Menu, навести фокус на Kinolune; `-fixture-library -fixture-profiles -fixture-app-lock` — должна остаться статичная картинка.
- Музыка tvOS (TV-013) — `TVApp/Sources/Music`: `MusicPlayer` (очередь, один на приложение, в `RootView`), `MusicModel` (списки из `music_library` ядра), движок — `AudioPlayer` из `AlphaAudioKit`. UI-тесты (`MusicUITests`) — на `FixtureMusic`: без файлов звук имитируется, `TEST_RUNNER_TV_MUSIC_CLIPS=<папка с аудио>` — первый альбом играет настоящий libmpv; `-fixture-music-short` — треки по 10 секунд.
- Twitch tvOS (TV-012) — `TVApp/Sources/Twitch` над `TwitchService` ядра, видео — AVPlayer. Воспроизведение есть и в store-сборке tvOS: выключатель `PA_TVOS_TWITCH` в `tools/bindings/build-xcframework.sh` (ADR-0246); выключено — вместо видео QR-код. Вход — если при `xcodebuild` в окружении есть `KINOLUNE_TWITCH_CLIENT_ID`. UI-тесты (`TwitchUITests`) — на `FixtureTwitch`, без сети: `-fixture-twitch-signed-in`, `-fixture-twitch-store` (выключатель выключен); видео — `TEST_RUNNER_TV_TWITCH_CLIP=<файл mp4>`.
- **Живая проверка плеера на своей медиатеке и NAS** (симулятор Apple TV 4K, один на машину):
  1. Собрать ядро и библиотеки: `tools/bindings/build-xcframework.sh tvos-sim`, xcframework libmpv (см. выше), `tools/libsmb2/build.sh tvos-sim-arm64`; `cd TVApp && xcodegen generate`.
  2. Собрать и поставить: `xcodebuild build -project TVApp.xcodeproj -scheme TVApp -destination 'id=<симулятор>' -derivedDataPath <dd вне ~/Desktop> ARCHS=arm64`, затем `xcrun simctl boot <симулятор>`, `xcrun simctl install <симулятор> <dd>/Build/Products/Debug-appletvsimulator/TVApp.app`, один раз `xcrun simctl launch <симулятор> app.kinolune.tv` (создаст контейнер) и `xcrun simctl terminate <симулятор> app.kinolune.tv`.
  3. Положить копию рабочей базы (рабочую не трогать): `C=$(xcrun simctl get_app_container <симулятор> app.kinolune.tv data)`, `mkdir -p "$C/Library/Application Support/Kinolune"`, `sqlite3 <рабочая kinolune-core.db> ".backup '$C/Library/Application Support/Kinolune/kinolune-core.db'"`. Пароли источников в копию не попадают (они в связке ключей исходного устройства).
  4. Запустить приложение (`xcrun simctl launch <симулятор> app.kinolune.tv`), открыть фильм или серию → «Смотреть»/«Продолжить» (Play/Resume). Если источнику нужен пароль, появится окно «Введите пароль для источника «…»»: Select на поле → системная клавиатура (в симуляторе можно печатать с клавиатуры Mac: I/O → Keyboard → Connect Hardware Keyboard) → Done → Save. Пароль сохраняется в Keychain симулятора через ядро; повторно не спрашивается. Заранее (без плеера) — Settings → Sources: выбрать источник со статусом «Needs a password…».
  5. После проверки: `xcrun simctl uninstall <симулятор> app.kinolune.tv` (удаляет копию базы), `xcrun simctl keychain <симулятор> reset` (пароль в Keychain симулятора переживает удаление приложения) и `xcrun simctl shutdown all`; DerivedData — удалить. Снимки с медиатекой владельца в `docs/qa/` разрешены, учётные данные и адрес NAS — нет.
  6. Без своей медиатеки: `SetupLiveUITests` и `PlayLiveUITests` с временным сервером SMB на этом же Mac — `docs/checks/done/tvos-PLAY-APL-003.md`. Страницы на копии базы без NAS — `LibraryLiveUITests`.
- Всё, что может зависеть от Kinolune+, читает доступность через `Entitlements` (`TVApp/Sources/Plus/Entitlements.swift`, по умолчанию `LocalFree`, ADR-0136); к бэкенду напрямую не обращаться.
- `CARGO_TARGET_DIR` и `-derivedDataPath` держать вне `~/Desktop`, если он синхронизируется с iCloud: сборка там может стоять часами на вводе-выводе.
- Конкретному симулятору tvOS при сборке нужен `ARCHS=arm64` (в xcframework только arm64-слой симулятора).
- В CI tvOS-приложение собирает и тестирует job `tvapp` в `.github/workflows/apple-core.yml` (macos-15); скриншот Home из симулятора — артефакт `tvos-home-screenshot`. Ручной запуск: `gh workflow run apple-core.yml --ref <ветка>`.
- Иконки — `PaIcon` и `PaIcons.xcassets` из `design/icons/generated/apple` (DSN-004); цвета — `TVApp/Sources/Theme.swift` (копия токенов до `Tokens.swift` из DSN-003).

## Правила области

- В каждом `.swift` первой строкой `// SPDX-License-Identifier: MPL-2.0`.
- libmpv и FFmpeg — только наши LGPL-2.1-сборки из `tools/mpv` через пакет `MPVLGPL` (PLAY-APL-013); MPVKit (FFmpeg LGPL-3.0) не подключаем.
- SF Pro и SF Symbols — только на Apple-платформах, в репозиторий не кладём.
- Подпись и сертификаты — только в CI-окружении `store` (см. [docs/dev/secrets.md](../../docs/dev/secrets.md)); локально — автоматическая подпись разработчика, без коммита профилей.

## Симулятор Apple TV

Заставка tvOS падает в симуляторе после 5 минут простоя (окно «IdleScreen неожиданно завершило работу»), к приложению это не относится. После загрузки симулятора отключите её:

```bash
xcrun simctl spawn booted defaults write com.apple.TVScreenSaver ActivationDelay -int 100000
```
