<!-- SPDX-License-Identifier: MPL-2.0 -->

# Kinolune для macOS (PKG-019)

Сборка для прямой загрузки из GitHub Releases: `kinolune-<версия>-macos-arm64.dmg` (Apple silicon)
и `kinolune-<версия>-macos-x86_64.dmg` (Intel), macOS 12 и новее. Решения — ADR-0089.

## Как поставить (для владельца и пользователей)

Пока в CI нет ключей Apple, приложение подписано ad-hoc, без Apple Developer ID, и не нотаризовано (это PKG-008 и PKG-012),
поэтому Gatekeeper не пускает его при первом запуске («Не удаётся открыть Kinolune» или «Apple не может
проверить…»).

1. Скачайте DMG для своего Mac (из релиза или артефакта `macos` прогона CI), откройте его и
   перетащите `Kinolune.app` на ярлык «Applications» в том же окне. Там же лежит «Установка —
   Install.txt» с командой из шага 2.
2. Откройте один раз в обход Gatekeeper — любым способом:
   - щёлкните `Kinolune.app` правой кнопкой (или с Control) → «Открыть» → «Открыть» в диалоге;
   - на macOS 15 и новее кнопки «Открыть» в диалоге может не быть: «Системные настройки» →
     «Конфиденциальность и безопасность» → внизу «Всё равно открыть» рядом с сообщением о Kinolune;
   - или в Терминале: `xattr -dr com.apple.quarantine /Applications/Kinolune.app`.
3. Дальше приложение запускается как обычно.

macOS спросит разрешение на поиск устройств в локальной сети (общие папки, медиасерверы,
синхронизация) и на доступ к «Загрузкам», «Документам» и съёмным дискам, когда вы их добавите. Без
этих разрешений соответствующие функции не работают.

## Что внутри

| Компонент | Откуда | Где в бандле |
|---|---|---|
| Приложение Flutter (флейвор `full`) | `clients/flutter/app`, `flutter build macos --release` | `Contents/MacOS/Kinolune` |
| Rust-ядро `pa_frb` | Native Assets (`pa_core`), обе архитектуры | `Contents/Frameworks/pa_frb.framework` |
| libmpv (mpv `-Dgpl=false`) и FFmpeg (LGPL 2.1+) | наша сборка [`tools/mpv`](../../../tools/mpv/README.md), артефакты `libmpv-macos-arm64` и `libmpv-macos-x86_64` | `Contents/Frameworks/{Mpv,Avcodec,Avfilter,Avformat,Avutil,Swresample,Swscale}.framework` |
| libsmb2 (LGPL 2.1+) | [`tools/libsmb2`](../../../tools/libsmb2/README.md), артефакт `libsmb2-apple` | `Contents/Frameworks/libsmb2.7.dylib` |
| Лицензии | `LICENSE`, `THIRD-PARTY-NOTICES.md`, тексты libmpv/FFmpeg/libsmb2 | `Contents/Resources/licenses/` |

Готовые библиотеки media_kit для macOS (`media_kit_libs_macos_video`, архив libmpv-darwin-build) **не
используются**: мы не проверяли, что в них нет GPL-частей, а наша сборка проходит лицензионный гейт
`tools/mpv`. Вместо них приложение подключает локальный пакет
[`clients/flutter/packages/media_kit_libs_macos_video`](../../../clients/flutter/packages/media_kit_libs_macos_video)
с тем же именем: под этим именем его ищет podspec `media_kit_video`, чтобы собрать настоящий
видеовывод и слинковаться с `Mpv.framework`.

## Как собирается

CI: job `macos` в [`release-app.yml`](../../../.github/workflows/release-app.yml) (тег `app-v*` —
файл в релизе; ручной запуск — артефакты):

```bash
gh workflow run release-app.yml --ref <ветка> -f version=0.1.0-dev.1 -f platforms=macos
```

`platforms=macos` собирает только macOS (плюс libmpv и libsmb2 для Apple) и выкладывает артефакты
`macos` (zip) и `macos-smoke` (журнал и скриншот запуска).

Шаги (на Mac с Xcode, Flutter и rustup их можно повторить локально):

```bash
# 1. libmpv -> фреймворки в пакете (артефакты CI libmpv-macos-* или tools/mpv/build.sh macos-arm64)
packaging/app/macos/mpv-frameworks.sh clients/flutter/packages/media_kit_libs_macos_video/macos/Frameworks \
  <libmpv-macos-arm64> [<libmpv-macos-x86_64>]
# 2. приложение
cd clients/flutter/app
CARGO_KINOLUNE_FLAVOR=full flutter build macos --release --dart-define=KINOLUNE_FLAVOR=full
# 2а. по желанию — свой движок Apple (см. ниже), до сборки приложения
# 3. libsmb2, лицензии, ad-hoc подпись, zip
packaging/app/macos/package.sh clients/flutter/app/build/macos/Build/Products/Release/Kinolune.app \
  0.1.0-dev.1 dist <libsmb2-macos-arm64> [<libsmb2-macos-x86_64>]
```

Без шага 1 `pod install` останавливается с подсказкой: podspec пакета требует `Mpv.framework`.
С одним артефактом (`macos-arm64`) фреймворки получаются только arm64 — тогда и приложение
собирайте для одной архитектуры.

### Свой движок Apple (PLAY-APL-014)

Чтобы в приложении был «Новый движок плеера» (экспериментальные функции, по умолчанию выключен), перед
шагом 2:

```bash
PA_FLAVOR=full tools/bindings/build-xcframework.sh macos
clients/apple/MPVLGPL/scripts/make-xcframeworks.sh clients/apple/MPVLGPL/Frameworks \
  <libmpv-macos-arm64> [<libmpv-macos-x86_64>]
packaging/app/apple-engine.sh on macos && (cd clients/flutter/app && flutter pub get)
```

libmpv и FFmpeg тогда приходят вместе с движком, а `Mpv.framework` только переотдаёт их media_kit — вторых
копий в бандле нет. Скрипт пишет `clients/flutter/app/pubspec_overrides.yaml` (не в git); то, что после него
изменилось в `pubspec.lock` и `macos/`, не коммитить. Вернуть как было: `packaging/app/apple-engine.sh off`,
снова шаг 1 и `flutter pub get`. Релизная сборка сделает это сама, когда в `release-app.yml` включат `APPLE_ENGINE` (после первой проверенной сборки).

## Проверки в CI

- `package.sh`: в libmpv (`Mpv.framework`, со своим движком — `Libmpv.framework`) есть `-Dgpl=false` и нет `-Dgpl=true`, ни один Mach-O в бандле не
  ссылается на GPL/nonfree-библиотеки, ядро `pa_frb` на месте, подпись проходит
  `codesign --verify --deep --strict`, entitlements сохранены.
- Виджет `ContinueWidget.appex` (UI-078) на месте, подписан раньше приложения и сохранил песочницу. Его
  права — `entitlements/app.kinolune.ContinueWidget.plist`, тот же файл берёт Xcode; App Group не нужен.
- `tools/flavor/check-artifacts.sh full` на zip.
- Смоук: распакованное приложение запускается, через 30 с процесс жив, `screencapture` снимает экран.

## Подпись Developer ID (когда есть ключи)

`package.sh` не меняется и всегда делает образы с ad-hoc подписью. `sign-release.sh` берёт эти образы в
отдельной задаче, рядом с которой не работает чужой код: подписывает всё вложенное изнутри наружу, потом
приложение, нотаризует и скрепляет билетом приложение и новый DMG, спрашивает Gatekeeper. Из образа
уходит «Установка — Install.txt», из лицензий — текст про сборку без нотаризации. Новое расширение
(`.appex`, `.xpc`) требует своего файла в `entitlements/`, иначе релиз остановится.

## Не сделано

- Developer ID, hardened runtime и нотаризация готовы, но ждут ключей владельца (PKG-012): задачи
  `apple-preflight` и `macos-sign` в `release-app.yml`, скрипт `sign-release.sh`, права —
  `entitlements/app.kinolune.plist`. На настоящих ключах ещё не запускались. Что сделать владельцу —
  [docs/dev/apple-release.md](../../../docs/dev/apple-release.md).
- Homebrew: шаблон cask — [`packaging/homebrew`](../../homebrew/kinolune.rb.in), заполняется на каждом
  подписанном релизе и лежит в артефакте `release-<версия>`; нигде не опубликован.
- App Sandbox: выключен, пока у приложения нет security-scoped bookmarks для папок медиатеки
  (ADR-0089). Сборке для Mac App Store он понадобится.
- Аппаратное декодирование с GL-интеропом VideoToolbox: libmpv собран без Cocoa (`gl-cocoa`), видео
  декодируется через `videotoolbox-copy` или программно.
