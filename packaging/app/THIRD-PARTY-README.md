<!-- SPDX-License-Identifier: MPL-2.0 -->

# Kinolune — лицензии и исходники сторонних библиотек · Third-party licences and sources

*English below.*

Kinolune распространяется по лицензии MPL-2.0. В этом архиве лежат:

- `kinolune-<версия>-licenses.tar.gz` — уведомления (`THIRD-PARTY-NOTICES.md`), Rust-крейты ядра с текстами их лицензий (`RUST-CRATES.md`), таблица всех зависимостей (`DEPENDENCIES.md`), тексты всех лицензий, состав libmpv/FFmpeg (`LIBMPV-COMPONENTS.md`), libsmb2 (`LIBSMB2.md`) и проверка нативных библиотек Android (`ANDROID-NATIVE-LIBRARIES.md`);
- `kinolune-<версия>-libmpv-sources.tar.xz` — исходный код libmpv, FFmpeg и их LGPL-зависимостей ровно тех версий, что в сборках (LGPL-2.1, раздел 6), вместе с нашими скриптами сборки и правками;
- `kinolune-<версия>-libsmb2-sources.tar.xz` — то же для libsmb2 (LGPL-2.1).

Эти библиотеки подключены динамически (отдельные файлы внутри приложения), поэтому их можно изменить, собрать и подставить вместо наших.

## Как заменить FFmpeg (libavcodec) в Linux-версии

Нужны Linux x86_64, Docker, около 3 ГБ на диске и 10–30 минут. Интернет нужен только на шаге 2, чтобы установить компилятор.

```bash
# 1. Исходники
tar -xJf kinolune-<версия>-libmpv-sources.tar.xz
cd project_alpha-libmpv-sources-*

# 2. Компилятор: Ubuntu 24.04, как у наших сборок
docker build -t kinolune-relink tools/mpv/docker

# 3. Свои правки, если нужны: файл .patch в папке tools/ffmpeg/patches/ffmpeg (создайте её), затем сборка
docker run --rm --network none -u "$(id -u):$(id -g)" -e HOME=/tmp \
  -v "$PWD:/src" -e PA_FF_CACHE=/src/upstream \
  kinolune-relink /src/tools/ffmpeg/build.sh linux-x86_64

# 4. Приложение: распаковать AppImage …
chmod +x kinolune-<версия>-x86_64.AppImage
./kinolune-<версия>-x86_64.AppImage --appimage-extract
app=squashfs-root/usr/lib/kinolune
#    … или взять установленный пакет .deb/.rpm: app=/opt/kinolune (тогда шаг 5 — с sudo)

# 5. Подставить свои библиотеки под теми же именами
for lib in "$app"/lib/libav*.so.* "$app"/lib/libsw*.so.*; do
  new="tools/ffmpeg/out/linux-x86_64/lib/$(basename "$lib")"
  if [ -e "$new" ]; then cp -L "$new" "$lib"; fi
done

# 6. Запустить
./squashfs-root/AppRun        # или kinolune, если это установленный пакет
```

Подставляйте все библиотеки FFmpeg из одной сборки: у них общие внутренние функции. Собирать не в Docker тоже можно — список пакетов в `tools/mpv/docker/Dockerfile`; на системе новее Ubuntu 24.04 результат заработает на ней же, но не на более старых.

Другие библиотеки и системы:

- **libmpv** — `tools/mpv/build.sh linux-x86_64`, результат `tools/mpv/out/linux-x86_64/lib/libmpv.so.2`. Эта сборка скачивает компилятор Rust и крейты для libdovi (MIT), поэтому `--network none` не подойдёт;
- **libsmb2** — архив `…-libsmb2-sources.tar.xz`, `tools/libsmb2/build.sh linux-x86_64`, файл `lib/libsmb2.so.7`;
- **Windows** — те же команды с `windows-x86_64`, файлы `.dll` лежат рядом с `Kinolune.exe`;
- **macOS** — сборка на Mac с Xcode (`macos-arm64` или `macos-x86_64`), библиотеки — в `Kinolune.app/Contents/Frameworks`; после замены подписать приложение заново: `codesign --force --deep -s - Kinolune.app`;
- **Android** — `android-arm64-v8a` или `android-armeabi-v7a`, файлы `lib/<архитектура>/*.so` внутри APK; после замены выровнять (`zipalign -P 16 4`) и подписать APK своим ключом, прежнюю установку удалить.

Скрипты сборки и правки того же коммита — в репозитории <https://github.com/DenisHumen/kinolune>, каталоги `tools/ffmpeg`, `tools/mpv`, `tools/libsmb2`.

---

Kinolune is MPL-2.0. This archive holds the third-party notices and licence texts, plus the corresponding source code of the LGPL libraries shipped in the builds (libmpv, FFmpeg, libsmb2; LGPL-2.1 §6) with our build scripts and patches. The libraries are linked dynamically (separate files inside the app), so you can change them, build them and put them in place of ours.

## Replacing FFmpeg (libavcodec) in the Linux version

You need Linux x86_64, Docker, about 3 GB of disk and 10–30 minutes. Only step 2 needs the internet, to install a compiler. The commands are the ones above:

1. unpack the sources;
2. build the compiler image (Ubuntu 24.04, as in our builds);
3. put your `.patch` files into `tools/ffmpeg/patches/ffmpeg` (create it; optional) and build, offline;
4. unpack the AppImage, or use `/opt/kinolune` of an installed `.deb`/`.rpm` (step 5 then needs sudo);
5. copy your libraries over ours under the same names, all of FFmpeg from one build;
6. start the app.

libmpv: `tools/mpv/build.sh linux-x86_64` (downloads a Rust toolchain and crates for libdovi, MIT). libsmb2: its own archive, `tools/libsmb2/build.sh linux-x86_64`. Windows: target `windows-x86_64`, the DLLs are next to `Kinolune.exe`. macOS: build on a Mac with Xcode, the libraries are in `Kinolune.app/Contents/Frameworks`; sign the app again with `codesign --force --deep -s - Kinolune.app`. Android: `lib/<abi>/*.so` in the APK; align it (`zipalign -P 16 4`), sign it with your own key and uninstall the previous copy.
