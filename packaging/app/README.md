<!-- SPDX-License-Identifier: MPL-2.0 -->
# packaging/app — сборка и релиз Flutter-приложения Kinolune

Задача R01-REL (релиз 0.1, ADR-0011, ADR-0012). Код приложения — `clients/flutter/app`, здесь только упаковка.

| Файл | Что делает |
|---|---|
| `.github/workflows/flutter.yml` | PR в `clients/flutter/**`: `dart format`, `flutter analyze`, тесты для приложения и каждого пакета; smoke-сборки Linux (с упаковкой) и Android debug. Обязательная проверка — `flutter-green` |
| `.github/workflows/release-app.yml` | Тег `app-v*` → сборка и GitHub Release; `workflow_dispatch` → dry run (артефакт `release-<версия>`, без публикации) |
| `linux/package.sh` | Linux-бандл Flutter → `kinolune-<v>-linux-<arch>.tar.gz` и `kinolune-<v>-<arch>.AppImage`, `<arch>` = `x86_64` или `aarch64` по ELF-заголовку исполняемого файла (appimagetool 1.9.1 и runtime для обеих архитектур закреплены по SHA-256; собирать на машине той же архитектуры, PKG-026) |
| `../linux/build-packages.sh` | tar.gz → `kinolune-<v>-linux-amd64.deb` и `kinolune-<v>-linux-x86_64.rpm` (на arm64 — `…-linux-arm64.deb` и `…-linux-aarch64.rpm`; nfpm 2.48.0 по SHA-256); репозитории APT/DNF — `../linux/build-repo.sh`, `linux-repo.yml` (PKG-023, ADR-0109) |
| `android/check-update-cert.sh`, `release-cert.sha256` | Все APK подписаны сертификатом вышедших версий, иначе Android не поставит новую поверх прежней (PKG-009) |
| `android/sign.sh` | Переподпись APK ключом из секретов (apksigner, v1+v2+v3) или оставляет debug-подпись |
| `android/check-native-licences.sh` | Лицензионный гейт APK: только наш набор libmpv из `tools/mpv`, FFmpeg — отдельными `libav*/libsw*` с «LGPL version 2.1 or later» без `--enable-gpl/nonfree/version3`, libmpv — `-Dgpl=false` без вшитого FFmpeg; иначе релиз падает |
| `android/play-bundle.sh`, `check-play-bundle.sh` | Бандл для Google Play и его проверка (PKG-027, [google-play.md](../../docs/dev/google-play.md)) |
| `lgpl-sources.sh` | Исходники libmpv/FFmpeg для релиза: архив `tools/mpv/build.sh sources`, сверенный с `BUILDINFO.txt` вложенных сборок (см. ниже) |
| `linux/relink-test.sh` | Проходит `THIRD-PARTY-README.md` вышедшего релиза: пересобирает FFmpeg из приложенных исходников без сети, подставляет в AppImage и играет файл (PKG-016) |
| `libsmb2-sources.sh` | То же для libsmb2 (LIB-019): архив `tools/libsmb2/build.sh sources`, сверенный с `BUILDINFO.txt` |
| `macos/sign-release.sh`, `apple/keychain.sh` | Developer ID, нотаризация и DMG без предупреждений, когда владелец добавит ключи Apple (PKG-008, [apple-release.md](../../docs/dev/apple-release.md)); временная связка ключей |
| `.github/workflows/testflight.yml`, `apple/testflight.sh` | iOS и tvOS в TestFlight, только вручную (PKG-012) |
| `../homebrew/kinolune.rb.in` | Шаблон cask, заполняет `tools/release/homebrew_cask.py`; не публикуется |
| `THIRD-PARTY-NOTICES.md`, `fetch-licences.sh` | Уведомления и тексты лицензий (свои — из `LICENSES/`, остальные скачиваются из SPDX license-list-data по закреплённому тегу с двух адресов; SHA-256 проверяется всегда); кладутся в tar.gz, AppImage и в `kinolune-<v>-licenses.tar.gz` |

Версия Flutter закреплена в `env.FLUTTER_VERSION` обоих workflow (сейчас 3.50.4) — менять вместе.

## Артефакты релиза

В релиз попадает только то, что ставят люди (решение владельца 2026-11-19): `kinolune-<v>-windows-x64-setup.exe`, `kinolune-<v>-macos-{arm64,x86_64}.dmg`, `kinolune-<v>-x86_64.AppImage`, `kinolune-<v>-linux-amd64.deb` и `kinolune-<v>-linux-x86_64.rpm` (PKG-023, `packaging/linux/`; rpm подписан ключом репозитория), `kinolune-<v>-android-{arm64-v8a,armeabi-v7a}.apk`, `SHA256SUMS` + `SHA256SUMS.minisig` и один архив `kinolune-<v>-third-party.tar` (лицензии `licenses.tar.gz`, исходники LGPL `libmpv-sources.tar.xz` и `libsmb2-sources.tar.xz`, README — `THIRD-PARTY-README.md`). APK x86_64 и universal, портативный zip Windows и tar.gz Linux собираются и остаются в артефактах workflow (тесты, сборка установщика, упаковщики), но в релиз не выкладываются; установленные из них копии при новой версии ведут на страницу релиза. Заметки релиза короткие, на русском и английском: текст аннотированного тега («что нового»), таблица «Скачать» по платформам, свёрнутый «Первый запуск» и одна строка про проверку и лицензии; состав LGPL-компонентов и отчёт гейта — в архиве и в сводке workflow.

- `versionCode` Android = номер запуска workflow (`github.run_number`), монотонно растёт; split-APK получают `+1000×ABI` (так делает Flutter). Обновляться стоит в пределах одного вида APK (split или universal).
- Версия с суффиксом (`0.1.0-rc.1`) публикуется как pre-release.

## Лицензии libmpv / FFmpeg (LGPL)

Оба платформенных артефакта несут **нашу** сборку libmpv + FFmpeg под LGPL-2.1+ из
[`tools/mpv`](../../tools/mpv/README.md) (PLAY-002, PLAY-013). Релиз собирает её в том же запуске:
`release-app.yml` вызывает `libmpv.yml` (`workflow_call`, `release: true` — только Linux x86_64 и arm64,
три Android-ABI и архив исходников; кэш сборок с `main` переиспользуется).

- **Android.** Приложение подменяет `media_kit_libs_android_video` локальным пакетом
  [`clients/flutter/packages/media_kit_libs_android_video`](../../clients/flutter/packages/media_kit_libs_android_video/README.md)
  (`dependency_overrides`): Java-обвязка media_kit та же, но готовые jar (FFmpeg LGPL-3.0 внутри
  `libmpv.so`) не скачиваются. Перед `flutter build apk` шаг релиза кладёт наш набор в `jniLibs`:
  `tools/mpv/bundle.sh android <jniLibs> <libmpv-android-*>`. Release-сборка без набора падает.
  Гейт `check-native-licences.sh` проверяет каждый APK и ABI: только наш набор, FFmpeg — «LGPL
  version 2.1 or later» отдельными библиотеками, `libmpv.so` — `-Dgpl=false` без вшитого FFmpeg.
  FFmpeg-расширение Media3 (`libffmpegJNI.so`, Apache-2.0, PLAY-AND-004, ADR-0163) кладётся из артефактов
  `media3-ffmpeg-android-*` того же запуска в `pa_player_android/android/ffmpeg-ext`; гейт требует его в каждом
  APK и ABI и проверяет, что FFmpeg оно берёт только из `libavcodec.so`, `libswresample.so`, `libavutil.so`.
- **Linux.** `flutter build linux` идёт с `PKG_CONFIG_PATH=<libmpv-linux-x86_64>/lib/pkgconfig`
  (без `libmpv-dev`), `package.sh` с `PA_LIBMPV_DIR=<libmpv-linux-x86_64>` вызывает
  `tools/mpv/bundle.sh linux`: `libmpv.so.2` и FFmpeg — в `lib/`, лицензии и `BUILDINFO.txt` —
  в `licenses/libmpv/`, у `libmedia_kit_video_plugin.so` — `RUNPATH=$ORIGIN`. `AppRun` и `pa_player`
  открывают именно эту копию. Системная libmpv больше не нужна; нужен glibc ≥ 2.39 (сборка на Ubuntu 24.04).
- **Исходники.** `lgpl-sources.sh` берёт архив `libmpv-sources` того же запуска (все исходные архивы,
  оба рецепта и патчи), проверяет, что каждый SHA-256 из `BUILDINFO.txt` вложенных сборок есть в его
  `SHA256SUMS`, и кладёт его в релиз как `kinolune-<v>-libmpv-sources.tar.xz` (LGPL-2.1 §6:
  исходники «из того же места»). Таблица компонентов — в заметках релиза и `LIBMPV-COMPONENTS.md`.
- Тексты лицензий: SPDX-тексты скачивает `fetch-licences.sh` (тег и SHA-256 закреплены), файлы
  лицензий upstream из сборки — в `licenses/libmpv/` архива лицензий. Флаттеровский `NOTICES`
  кладётся в Linux-архивы как `licenses/FLUTTER-NOTICES.txt`; в Android он доступен на экране
  лицензий приложения (`showLicensePage`).

## Лицензия libsmb2 (LGPL, LIB-019)

SMB-источники работают через LGPL-2.1+ libsmb2 из [`tools/libsmb2`](../../tools/libsmb2/README.md)
(ADR-0033): ядро загружает её в рантайме, наши бинарники её не линкуют. `release-app.yml` вызывает
`libsmb2.yml` (`release: true` — Linux x86_64, три Android-ABI и архив исходников).

- **Android.** `tools/libsmb2/bundle.sh android` кладёт `libsmb2.so` в те же `jniLibs`, что и libmpv;
  release-сборка без неё падает, гейт `check-native-licences.sh` требует `libsmb2.so` в каждом APK и ABI
  и проверяет, что никакая другая библиотека не определяет `smb2_*` (нет статической копии).
- **Linux.** `package.sh` с `PA_LIBSMB2_DIR=<libsmb2-linux-x86_64>` кладёт `lib/libsmb2.so.7`, лицензии и
  `BUILDINFO.txt` — в `licenses/libsmb2/`. `pa-smb2` ищет `lib/libsmb2.so.7` рядом с исполняемым файлом
  раньше системной. Smoke-тест релиза загружает её и проверяет, что `libpa_frb.so` не содержит `smb2_*`.
- **Исходники.** `libsmb2-sources.sh` сверяет архив `libsmb2-sources` того же запуска с `BUILDINFO.txt`
  и кладёт его в релиз как `kinolune-<v>-libsmb2-sources.tar.xz`; заметка — в заметках релиза и
  `LIBSMB2.md` архива лицензий, тексты лицензий — в `licenses/libsmb2/`.

Локальная сборка APK: `clients/flutter/app/tool/native_libs.sh fetch` (свежие CI-артефакты) или
`build` (из рецептов `tools/mpv` и `tools/libsmb2`) кладёт libmpv и libsmb2 в jniLibs, затем
`flutter build apk`. Вручную: собрать `tools/mpv/build.sh android-<abi>` и `tools/libsmb2/build.sh android-<abi>`
(или `docker-build.sh`) либо скачать CI-артефакты, выполнить оба `bundle.sh android` (см. README пакета).

## Шаги владельца

1. **Ключ подписи Android (один раз, хранить вне репозитория и с резервной копией — потеря ключа = пользователи не смогут обновиться):**
   ```sh
   keytool -genkeypair -v -keystore kinolune-release.jks -alias kinolune \
     -keyalg RSA -keysize 4096 -validity 10000
   base64 -w0 kinolune-release.jks > kinolune-release.jks.b64
   ```
2. **Секреты репозитория** (Settings → Secrets and variables → Actions → New repository secret):
   `ANDROID_KEYSTORE_BASE64` (содержимое `.b64`), `ANDROID_KEY_ALIAS` (`kinolune`), `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD`.
   Без них релиз собирается, но APK подписаны одноразовым debug-ключом CI, и заголовок релиза помечен «Android debug-signed»: такие APK нельзя обновить следующим релизом без удаления.
3. **Перед тегом — precheck и dry run** ([docs/dev/release.md](../../docs/dev/release.md), PKG-025): на сервере сборки
   `tools/release/precheck.sh <версия> --notes notes.md --github` — Linux и Android локально за 10–20 минут, Windows и macOS —
   `release-app.yml` в режиме dry run на GitHub (Actions → «Release app» → Run workflow; ничего не публикуется, артефакт `release-<версия>`).
4. **Релиз** — только когда precheck сказал «можно выпускать» и dry run зелёный. Аннотированный тег — его текст становится заметками релиза:
   ```sh
   git tag -a app-v0.1.0 -F notes.md && git push origin app-v0.1.0
   ```
5. По желанию: защитить теги `app-v*` (Settings → Rules → Tag rulesets), чтобы их могли создавать только мейнтейнеры.
6. **Подпись релизов для обновления из приложения** (PKG-018, [ADR-0088](../../docs/adr/0088-in-app-updates.md), BUG-047): отдельный ключ minisign без пароля (`rsign generate -W`, не ключ конфига); публичный ключ — в `updates.release_public_key` подписанного конфига ([remote-config.md](../../docs/dev/remote-config.md)). С этого момента приложение не ставит релиз без верной подписи, поэтому подписывается каждый релиз: задача `sign` в `release-app.yml` подписывает `SHA256SUMS` на теге и **роняет релиз, если ключа нет**. Ключ читает только задача в защищённом окружении `release`:
   - Settings → Environments → `release` → **Required reviewers**: владелец; **Deployment branches and tags** → Selected → правило тега `app-v*` (и `os-v*`, `main` — их использует `distro.yml`, задача `promote` с `main`).
   - В этом окружении → **Environment secrets** → `MINISIGN_RELEASE_KEY` (содержимое файла ключа), затем **удалить** одноимённый секрет репозитория (Settings → Secrets and variables → Actions): пока он есть, его видит любой workflow из ветки этого репозитория.
   - На каждом релизе GitHub попросит подтвердить развёртывание в `release` (Actions → запуск → **Review deployments**); до подтверждения задача `sign` ждёт, `publish` не начнётся.
   - Подписать вручную (если CI недоступен): скачать `SHA256SUMS`, `rsign sign -W -s kinolune-release.key -x SHA256SUMS.minisig SHA256SUMS`, приложить к релизу `gh release upload app-v<v> SHA256SUMS.minisig`.

   Обновление Android из приложения работает только с постоянным ключом из шагов 1–2: APK с разными debug-ключами Android поверх не ставит.

## Требования к приложению (R01-APP)

- Путь `clients/flutter/app`, release-сборка Android подписывается debug-ключом по умолчанию (как в шаблоне `flutter create`) — CI сам переподписывает APK; не требовать `key.properties` для сборки.
- В Linux бандле ровно один исполняемый файл в корне (раннер Flutter).
- Закоммитить `pubspec.lock` — релиз ставит зависимости с `--enforce-lockfile`.
