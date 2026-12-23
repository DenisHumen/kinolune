<!-- SPDX-License-Identifier: MPL-2.0 -->

# Настройка среды разработчика

От чистой машины до запущенного Kinolune. Команды выполняются из корня репозитория, если не сказано другое. Команды для Linux проверены в новом контейнере, что именно — [в конце](#что-проверено).

## Что на чём собирается

| Хотите собрать | Нужна машина |
|---|---|
| Rust-ядро, медиасервер | Linux, macOS или Windows |
| Приложение для Linux | Linux |
| Приложение для Android и Android TV | Linux, macOS или Windows |
| Приложение для Windows | Windows |
| Приложение для macOS, iPhone и iPad, Apple TV | Mac с Xcode |
| Kinolune OS | Linux с Podman, см. [distro/AGENTS.md](../../distro/AGENTS.md) |

Платный аккаунт Apple не нужен: симуляторы и сборка для Mac работают без него.

## 1. Поставить инструменты

Нужны git и git-lfs, остальное подскажет скрипт. Место на диске: 15 ГБ хватает для ядра и приложения на одной платформе, с Android и эмулятором нужно около 40 ГБ.

```bash
git clone https://github.com/DenisHumen/kinolune.git
cd kinolune
tools/bootstrap/bootstrap.sh
```

На Windows — то же в PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File tools\bootstrap\bootstrap.ps1
```

Скрипт ставит закреплённые версии Rust, Flutter, JDK, Go, Node и `just` в домашний каталог. Прав администратора он не просит. Если не хватает системных пакетов, он напечатает готовую команду: выполните её и запустите скрипт ещё раз. Повторяйте, пока не увидите `environment is ready`.

Android не нужен — добавьте `--skip android` (на Windows `-Skip android`). Если нужен, скрипт попросит прочитать и принять лицензии Android SDK: `sdkmanager --licenses`. Когда SDK установлен, задайте в оболочке `ANDROID_HOME` (путь напечатает скрипт) и добавьте в `PATH` папки `cmdline-tools/latest/bin`, `platform-tools` и `emulator` из него.

Затем включите mise в своей оболочке, чтобы `flutter`, `just` и `java` брались нужных версий:

```bash
echo 'eval "$(~/.local/bin/mise activate bash)"' >> ~/.bashrc   # zsh: activate zsh и ~/.zshrc
exec bash
```

Проверка, что всё поставленное работает (несколько минут):

```bash
just bootstrap test
```

Подробно о скрипте и закреплённых версиях — [tools/bootstrap/README.md](../../tools/bootstrap/README.md).

**Вместо установки — контейнер.** В VS Code: «Dev Containers: Reopen in Container». В нём есть всё для ядра, сервера, Linux и Android. Первая сборка образа занимает от 10 до 30 минут.

## 2. Скачать шрифты

Шрифтов интерфейса в git нет. Без них сборка приложения падает с «unable to locate asset entry».

```bash
node design/scripts/fonts-fetch.mjs
```

## 3. Собрать и запустить

Приложение лежит в `clients/flutter/app`. Ядро на Rust собирается вместе с ним, отдельно его собирать не нужно. Первая сборка долгая, следующие быстрые.

Есть два вида сборки: `store` (по умолчанию) и `full` (ещё и встроенный Twitch). Вид задаётся дважды, для Rust и для Dart, одинаково:

```bash
export CARGO_KINOLUNE_FLAVOR=full        # для ядра
# и --dart-define=KINOLUNE_FLAVOR=full   # для flutter
```

Подробно — [flavors.md](flavors.md). Примеры ниже собирают `store`.

В пустом приложении нажмите на первом экране «Открыть демо-медиатеку»: появятся фильмы и сериалы, свои файлы не нужны.

### Linux

```bash
cd clients/flutter/app
flutter pub get
flutter run -d linux
```

### Android и Android TV

APK без нашей библиотеки плеера закрывается сразу после запуска, поэтому сначала скачайте её:

```bash
clients/flutter/app/tool/native_libs.sh prebuilt android-arm64-v8a android-x86_64
clients/flutter/app/tool/native_libs.sh install
```

`arm64-v8a` — телефоны и приставки, `x86_64` — эмулятор. Папки по SMB в такой сборке не откроются: для них нужна ещё libsmb2, её вместе с libmpv скачивает `native_libs.sh fetch` (нужен вход в GitHub через `gh auth login`).

Эмулятор телефона создаётся один раз:

```bash
sdkmanager emulator "system-images;android-36;google_apis;x86_64"
avdmanager create avd -n kinolune-phone -k "system-images;android-36;google_apis;x86_64" -d pixel_7
```

Android TV:

```bash
sdkmanager "system-images;android-36;android-tv;x86_64"
avdmanager create avd -n kinolune-tv -k "system-images;android-36;android-tv;x86_64" -d tv_1080p
```

На Mac с процессором Apple вместо `x86_64` пишите `arm64-v8a`.

```bash
emulator -avd kinolune-phone &
cd clients/flutter/app
flutter run                              # на запущенном эмуляторе или подключённом телефоне
flutter build apk --debug                # или только собрать APK
```

### macOS

```bash
clients/flutter/app/tool/native_libs.sh prebuilt macos-arm64 macos-x86_64
packaging/app/macos/mpv-frameworks.sh \
  clients/flutter/packages/media_kit_libs_macos_video/macos/Frameworks \
  ~/.cache/kinolune-native/libmpv-macos-arm64 ~/.cache/kinolune-native/libmpv-macos-x86_64
cd clients/flutter/app
flutter run -d macos
```

Без первых двух команд `pod install` остановится и попросит `Mpv.framework`.

### iPhone и iPad в симуляторе

```bash
clients/flutter/app/tool/native_libs.sh prebuilt ios-arm64 ios-sim-arm64
packaging/app/ios/mpv-frameworks.sh \
  clients/flutter/packages/media_kit_libs_ios_video/ios/Frameworks \
  ~/.cache/kinolune-native/libmpv-ios-arm64 ~/.cache/kinolune-native/libmpv-ios-sim-arm64
open -a Simulator
cd clients/flutter/app
flutter run
```

Симулятор работает только на Mac с процессором Apple. Если `codesign` падает с «resource fork… not allowed», репозиторий лежит в папке iCloud: перенесите его, например, в `~/code`.

**На своём iPhone без платного аккаунта.** Откройте `clients/flutter/app/ios/Runner.xcworkspace` в Xcode, войдите со своим Apple ID и в «Signing & Capabilities» выберите свою личную команду. Замените Bundle Identifier на свой. Возможности, которых нет у бесплатного аккаунта (например, пуши), из списка уберите. Такая сборка работает 7 дней, потом её нужно поставить заново. Эти правки не коммитьте.

### Apple TV

Это отдельное приложение на SwiftUI. Нужен XcodeGen: `brew install xcodegen`.

```bash
just apple tv-core       # ядро для Apple TV
just apple tv-test       # проект, сборка и тесты в симуляторе
```

Как поставить его в симулятор и подключить плеер — [clients/apple/AGENTS.md](../../clients/apple/AGENTS.md).

### Windows

В Git Bash, с Visual Studio 2022 и набором «Desktop development with C++»:

```bash
clients/flutter/app/tool/native_libs.sh prebuilt windows-x86_64
packaging/app/windows/mpv-libs.sh \
  clients/flutter/packages/media_kit_libs_windows_video/windows/libs \
  ~/.cache/kinolune-native/libmpv-windows-x86_64
cd clients/flutter/app
flutter run -d windows
```

Без первых двух команд CMake остановится с подсказкой.

### Медиасервер

```bash
just server run
```

Проверить, что он отвечает: `curl -sk https://localhost:8487/health`. Сертификат самоподписанный, поэтому нужен ключ `-k`. Данные лежат в `server/target/alpha-media`, код для первой настройки — там же в `setup-code.txt`.

Без FFmpeg 7 или новее сервер работает, но не узнаёт длительность и дорожки файлов и не делает превью. Путь к своей сборке задаёт `PA_FFMPEG_LIB_DIR`, собрать её — [tools/ffmpeg](../../tools/ffmpeg/README.md).

## 4. Тесты

Перед PR достаточно проверить то, что вы изменили. Полный набор прогонит CI.

| Что | Команда |
|---|---|
| Один крейт ядра | `cargo nextest run -p pa-library` |
| Линтер крейта | `cargo clippy -p pa-library --all-targets -- -D warnings` |
| Один тест приложения (из `clients/flutter/app`) | `flutter test test/settings_about_test.dart` |
| Анализ Dart (там же) | `flutter analyze` |
| Сервер | `just server check` |
| Плеер Android без устройства | `just core aar`, затем `just android test` (нужен свой Gradle 9) |

Все команды всех областей показывает `just --list --list-submodules`. Как устроены тесты — [testing.md](testing.md).

## Если не получилось

| Что видно | Что делать |
|---|---|
| `unable to locate asset entry` | Скачать шрифты, [шаг 2](#2-скачать-шрифты) |
| APK закрывается сразу после запуска | Скачать libmpv, [Android](#android-и-android-tv) |
| `flutter: command not found` | Включить mise в оболочке, [шаг 1](#1-поставить-инструменты) |
| `required packages were not found: libsecret-1` | Поставить системные пакеты: `tools/bootstrap/bootstrap.sh` напечатает команду |
| `cannot copy file … to "/usr/local/kinolune": Permission denied` | `flutter clean` и собрать снова: CMake запомнил путь с прошлой неудачной сборки |
| Сборка падает от нехватки памяти | `export CARGO_BUILD_JOBS=2` |
| При запуске ошибка про разные виды сборки | Задать `CARGO_KINOLUNE_FLAVOR` и `KINOLUNE_FLAVOR` одинаково |

Дальше: как взять задачу и открыть PR — [CONTRIBUTING.md](../../.github/CONTRIBUTING.md), устройство проекта — [architecture.md](architecture.md).

## Что проверено

2026-12-23, Dev Container без кэшей (Ubuntu 24.04, 8 ядер, 14 ГБ памяти), всё с `git clone`:

- образ контейнера собран за 10 минут;
- `just bootstrap test` прошёл за 5 минут;
- приложение для Linux собрано за 5 минут, запущено, демо-медиатека открывается;
- один тест приложения — 7 минут в первый раз, вместе со сборкой ядра;
- `just server check` прошёл, `just server run` отвечает на `/health`;
- APK собран за 8 минут и запущен на эмуляторе Android TV, созданном командами отсюда.

Не проверено по этому документу: macOS, iPhone, Apple TV и Windows. Их команды взяты из сборок CI. Проверка на устройствах — [macOS](../checks/macos/DOC-002.md), [Windows](../checks/windows/DOC-002.md). Не проверен и эмулятор телефона: его образ требует отдельной загрузки.
