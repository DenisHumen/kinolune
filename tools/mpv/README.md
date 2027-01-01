<!-- SPDX-License-Identifier: MPL-2.0 -->

# LGPL-сборка libmpv (PLAY-002)

Скрипты собирают **libmpv под LGPL v2.1+**: mpv с `-Dgpl=false`, libplacebo и libass,
динамически слинкованный с нашей LGPL-сборкой FFmpeg из [`tools/ffmpeg`](../ffmpeg/README.md).
Обоснование — [`docs/research/02-client-stack-playback.md`](../../docs/research/02-client-stack-playback.md)
§2.2, §3.1 и [ADR-0003](../../docs/adr/0003-native-player-surfaces-engines.md); первый потребитель —
media_kit в релизе 0.1 ([ADR-0012](../../docs/adr/0012-release-0-1-player-media-kit.md)).

Зачем своя сборка: готовые libmpv из пакетов media_kit и дистрибутивов не подходят.
`media_kit_libs_android_video` 1.3.8 скачивает `libmpv.so` со статически вшитым FFmpeg под
**LGPL v3** (`--enable-version3`), а системная libmpv в Debian/Ubuntu собрана как **GPL**.
Наша сборка — LGPL v2.1+, FFmpeg — отдельными `.so`, исходники и рецепт открыты.

## Что внутри

| Файл | Назначение |
|---|---|
| `versions.sh` | Закреплённые версии, URL и SHA-256: mpv, libplacebo, сабмодули libplacebo (glad, jinja2, markupsafe, fast_float, Vulkan-Headers), JNI-хелпер media_kit |
| `build.sh` | Точка входа: `list`, `fetch`, `<target>`, `sources` |
| `lib/mpv.sh` | **Единственное место** с опциями meson для mpv и libplacebo и списком запрещённых (GPL) возможностей |
| `check-license.sh`, `check_libmpv.c` | Лицензионная проверка: `config.h`, строки в бинарниках, вызов `mpv_client_api_version()` |
| `check_dop.c` | Проверка тишины и меток DoP из нашего патча 0010 (MUS-010) |
| `bundle.sh` | Хук для упаковки: кладёт libmpv туда, откуда её берёт media_kit (Linux-бандл, Android `jniLibs`) |
| `docker/Dockerfile`, `docker-build.sh` | Сборочный образ Ubuntu 24.04 (Linux, Windows через mingw-w64, Android с NDK) |
| `patches/<пакет>/*.patch` | Наши патчи к исходникам (применяются по алфавиту) |

FFmpeg и его зависимости (dav1d, libass, fribidi, harfbuzz, freetype, zlib) собираются
рецептом `tools/ffmpeg` без изменений: те же версии, флаги и лицензионный гейт. `build.sh`
подключает его скрипты и собирает FFmpeg в тот же каталог, что и libmpv.

## Конфигурация

Общие опции mpv (`lib/mpv.sh`):

```
-Dgpl=false -Dauto_features=disabled
-Dlibmpv=true -Dcplayer=false -Dbuild-date=false
-Dlua=disabled -Djavascript=disabled -Dcplugins=disabled -Dlibavdevice=disabled
-Dzlib=enabled -Dvector=enabled -Dgl=enabled -Dplain-gl=enabled
```

- `-Dauto_features=disabled` — аналог `--disable-autodetect` у FFmpeg: в сборку попадает только
  включённое явно.
- Без Lua, JavaScript и C-плагинов: скрипты mpv клиентам не нужны, управление идёт через client API.
- Вывод — render API OpenGL (через него рисует media_kit и Texture-путь ADR-0009).

По таргетам:

| Таргет | Видео | Аудио | hwdec |
|---|---|---|---|
| `linux-x86_64` | EGL + render API; Vulkan (`gpu-next`, `--wid`) для HDR под Wayland | PulseAudio, ALSA | VA-API (libva, libdrm) |
| `android-*` (`arm64-v8a`, `armeabi-v7a`, `x86_64`) | EGL (Android Surface) | AudioTrack, AAudio, OpenSL ES | MediaCodec |
| `windows-x86_64` | WGL + render API; Direct3D 11 (`gpu-next`, `--wid`) для HDR | WASAPI | D3D11VA, DXVA2 |
| `macos-arm64`, `macos-x86_64` | render API; Vulkan (MoltenVK) в `CAMetalLayer` | CoreAudio | VideoToolbox (`videotoolbox-gl`, `videotoolbox-pl`) |
| `ios-arm64`, `ios-sim-arm64`, `tvos-arm64`, `tvos-sim-arm64` | Vulkan (MoltenVK) в `CAMetalLayer`, `gpu-context=moltenvk` | AudioUnit | VideoToolbox (`videotoolbox-pl`) |

Apple-цели (PLAY-APL-013, [ADR-0183](../../docs/adr/0183-apple-lgpl21-libmpv-xcframeworks.md)) — для AlphaPlayerKit
(`vo=gpu-next`, `gpu-api=vulkan`, `gpu-context=moltenvk`, `--wid` — указатель на `CAMetalLayer`). Контекст
`moltenvk` — наш патч `patches/mpv/0004-…` (в апстриме только оконный контекст macOS на Swift). libplacebo
собирается с Vulkan и glslang (16.6.0, из исходников через CMake, без SPIRV-Tools); Vulkan-драйвер —
статическая `libMoltenVK.a` из релиза Khronos (Apache-2.0, закреплён по SHA-256, без Vulkan-loader:
`vulkan.pc` указывает прямо на неё). Всё это вшито в `libmpv.2.dylib`; FFmpeg — отдельные dylib, как
везде. xcframework из этих артефактов собирает [`clients/apple/MPVLGPL`](../../clients/apple/MPVLGPL/README.md).

Патч `patches/libplacebo/0002-…` (BUG-225): на видеокарте виртуальной машины macOS («Apple Paravirtual device»,
раннеры GitHub) libplacebo не кладёт текстуры в память, доступную процессору, — драйвер там падает на первом же
программно декодированном кадре.

Патч `patches/mpv/0006-…` (PLAY-DSK-011, macOS): `videotoolbox-gl` без Cocoa. Кадр декодера попадает в OpenGL-текстуру
приложения без копии через память; коду нужен только текущий контекст CGL, а в апстриме он собирается лишь с окном Cocoa.

libplacebo собирается статически и вшивается в libmpv. На Android — только OpenGL, без
Vulkan, D3D11 и shaderc/glslang. На Windows — ещё Direct3D 11 (PLAY-DSK-003,
[ADR-0259](../../docs/adr/0259-windows-hdr-window-under-the-app.md)): shaderc (с glslang и SPIRV-Tools)
и SPIRV-Cross собираются из исходников через CMake и тоже вшиваются статически; Dolby Vision (reshaping RPU) — встроенной реализацией libplacebo (`-Ddovi`).

**Linux под Wayland (PLAY-DSK-003, [ADR](../../docs/adr/NNNN-linux-hdr-surface-under-flutter.md)).** libplacebo собирается с Vulkan и glslang.
Контекст `waylandembed` — наш патч `patches/mpv/0009-…`: libmpv рисует в поверхность приложения, а `--wid` указывает на
структуру `mp_wayland_embed`. Зависимости от `libvulkan` нет: `vulkan_dlopen.c` открывает `libvulkan.so.1` во время
работы. Проверочные полосы профиля 5 делает `tests/dovi/make_bars.py`.

**Кадр из декодера прямо в текстуру Flutter (Windows, PLAY-DSK-010).** `-Degl-angle=enabled` включает в mpv
`d3d11-egl`: кадр D3D11VA попадает в OpenGL ES приложения (ANGLE, `libEGL.dll` грузится во время работы), минуя
оперативную память. Нужны только заголовки: EGL-Registry Khronos и `eglext_angle.h` из ANGLE. Патч
`patches/mpv/0005-…` чинит апстрим: mpv 0.42 растягивал на экран и служебные строки декодера (1088 вместо 1080).
Нет нужных расширений у видеокарты — mpv сам берёт `d3d11va-copy`.

**libdovi (PLAY-014, [ADR о libdovi](../../docs/adr/)).** libplacebo собирается с `-Dlibdovi=enabled`:
libdovi (C API крейта `dolby_vision` 3.4.0 из dovi_tool, MIT, Rust) читает из RPU профилей 5 и 8
яркость каждой сцены (L1: `max_pq`, `avg_pq`), и тон-маппинг libplacebo работает по ней, а не по
статическим MaxCLL/мастерингу. `lib/rust.sh` ставит закреплённый Rust (как `rust-toolchain.toml`) и
cargo-c в `build/rust` (свой `~/.cargo` не нужен, Docker-образы прежние), cargo-c собирает статическую
`libdovi.a` + `dovi.pc` с `--locked` (Cargo.lock апстрима из крейта). tvOS — tier 3 у Rust: std
собирается из `rust-src` того же тулчейна (`build-std`, без nightly). Всё вшито в libmpv, отдельной
библиотеки нет. Лицензии Rust-крейтов (только обычные зависимости цели) — `share/licenses/libdovi-crates.txt`
и `libdovi-crates-LICENSES.txt`, плюс лицензия std Rust; гейт пропускает только пермиссивные
(MIT, Apache-2.0, BSD, Zlib, ISC, Unicode, …). В сборке (Linux, macOS arm64) `check_libdovi.c` гоняет через
статическую libdovi вызовы libplacebo: RPU профилей 5 и 8.1 с известным L1 → NAL → разбор. Путь DV
целиком — `tests/dovi`: синтетические сэмплы профилей 5 и 8.1 (наш testsrc2 + RPU из JSON,
`make_samples.sh`; материалов Dolby нет), `check_dovi.py` требует, чтобы `video-params/max-pq-y`/`avg-pq-y`
дали L1 обеих сцен. Важно: на FFmpeg 9 L1 приходит и из `AVDOVIMetadata` самого FFmpeg, так что этот
тест проходит и без libdovi; libdovi — второй, независимый разбор RPU (ADR о libdovi).
Патч `patches/libdovi/0001-…` (BUG-268): C-библиотека собрана с `panic=abort`, и испорченный RPU завершал всю
программу. Теперь это ошибка разбора, а контрольная сумма сверяется до него. `check_libdovi.c` проверяет это на
200 000 испорченных RPU с верной суммой.

**Профиль 7, диск UHD (PLAY-017).** Отдельного перевода в 8.1 нет: mpv 0.42 и FFmpeg 9 сами берут RPU из
улучшающего слоя, лежит он в той же дорожке (MKV) или в своей (PID 0x1015 в `.m2ts`), а `gpu-next` применяет и сам
слой (FEL). Другие выводы, как и для 8.1, показывают базовый слой HDR10 с яркостью сцен из RPU. Два патча нужны, когда
фильм — несколько клипов одной EDL-лентой, как его открывает приложение:
- `patches/mpv/0007-…`: лента теряла связь слоёв — вторая дорожка видео в меню и фильм без Dolby Vision. Дорожки ленты берутся из первого клипа: если слоя нет в нём, весь фильм идёт как HDR10;
- `patches/mpv/0008-…`: каждый клип `.m2ts` терял первую группу кадров, до секунды, с любым кодеком.

`tests/dovi/make_p7.py` делает из `p81.hevc` два клипа, как на диске; `check_dovi.py` играет их порознь и лентой и
считает каждый кадр.

```sh
python3 tools/mpv/tests/dovi/check_dovi.py --lib tools/mpv/out/linux-x86_64/lib/libmpv.so.2
```

**Точный вывод на USB-ЦАП, Android (MUS-009).** Патч `patches/mpv/0009-…` добавляет опцию `aaudio-pcm-format`
(`auto`, `s16`, `s24`, `s32`). Без неё mpv просит у AAudio только s16 или s32, а многие ЦАП объявляют 24 бита в трёх
байтах, и Android отдаёт их мимо микшера, лишь если формат потока совпал. s24 и s32 есть с API 31, ниже опция ничего не меняет.

**Тишина DSD для ЦАП (MUS-010).** DSD внутри PCM (DoP) — обычные 24-битные сэмплы с метками, но паузы, перемотку и стык
файлов mpv заполняет нулями без меток, и ЦАП выходит из режима DSD со щелчком. Патч `patches/mpv/0010-…` добавляет опцию
`audio-dop`: mpv узнаёт DoP по меткам, заполняет промежутки тишиной DSD (0x69), не сбивает чередование меток и ждёт
150 мс, пока ЦАП переключится. Обычная музыка не меняется. `check_dop.c` проверяет это при сборке для своей системы.
Собственный DoP в mpv 0.42 (`audio-spdif=dsd`) умеет только WASAPI и молчит нулями, поэтому не используется.

GPL-части mpv (`x11`, `dvdnav`, `cdda`, `dvbin`, `jack`, `oss-audio`, `caca`, `direct3d`,
`rubberband`) при `-Dgpl=false` выключены. Поэтому на Linux **нет X11-окна mpv**: libmpv
работает через render API (media_kit, ADR-0009), а HDR под Wayland — в поверхности приложения.

Лицензии компонентов: mpv, libplacebo, FFmpeg, fribidi — LGPL-2.1+; libass — ISC; dav1d — BSD-2;
libdovi и её Rust-крейты — MIT/Apache-2.0/Zlib/Unicode-3.0 (список — `libdovi-crates.txt`);
MoltenVK — Apache-2.0 и glslang — BSD/MIT/Apache-2.0 плюс сгенерированный Bison парсер под GPL-3.0 с
исключением Bison (Apple-цели, Windows и Linux); shaderc, SPIRV-Tools и SPIRV-Cross — Apache-2.0,
SPIRV-Headers — MIT (только Windows); заголовки EGL — Apache-2.0 и MIT, `eglext_angle.h` — BSD-3-Clause (только
объявления, только Windows);
harfbuzz — MIT; freetype — FTL; fast_float — MIT/Apache-2.0/BSL-1.0; Vulkan-Headers — Apache-2.0 или MIT (только объявления для заглушек Vulkan); glad — MIT (генератор),
сгенерированный загрузчик — CC0/Apache-2.0; JNI-хелпер media_kit — MIT. jinja2 и markupsafe
нужны только во время сборки. Системные библиотеки Linux (libva, libdrm, libEGL, libpulse,
libasound, zlib, fontconfig — MIT-подобная) линкуются динамически и не входят в артефакт.

Субтитры (PLAY-006, ADR-0119): libmpv сам рисует ASS со стилями, PGS и VobSub. libass на Linux
ищет шрифты через системный fontconfig (по имени из ASS и запасные для каждого символа); на
Android системного поставщика нет — клиент даёт каталог ссылок на системные шрифты
(`sub-fonts-dir`). Статические libass, FreeType, HarfBuzz, FriBidi и libplacebo скрыты внутри
libmpv (`-Wl,--exclude-libs,ALL` на Linux): наружу экспортируются только `mpv_*`, и системные
копии этих библиотек в процессе GTK-приложения не подменяются.

## Как собрать

Linux x86_64 и Windows x86_64 — в Docker (на хосте нужен только Docker):

```bash
PA_FF_JOBS=4 tools/mpv/docker-build.sh linux-x86_64
PA_FF_JOBS=4 tools/mpv/docker-build.sh windows-x86_64
ANDROID_NDK_VERSION=r28c tools/mpv/docker-build.sh android-arm64-v8a
```

Без Docker (нужны meson ≥ 1.3, ninja, nasm, pkg-config, python3, компилятор C/C++; на Linux ещё
`libva-dev libdrm-dev libegl-dev libpulse-dev libasound2-dev libfontconfig-dev zlib1g-dev`):

```bash
tools/mpv/build.sh linux-x86_64
ANDROID_NDK_HOME=/path/to/ndk tools/mpv/build.sh android-arm64-v8a
tools/mpv/build.sh macos-arm64          # только на macOS с Xcode (ещё ios-arm64, ios-sim-arm64,
                                         # tvos-arm64, tvos-sim-arm64; нужен cmake для glslang)
```

Результат — `tools/mpv/out/<target>/`: `lib/` (`libmpv.so.2` или `libmpv.so` на Android,
`bin/libmpv-2.dll` на Windows, `libmpv.2.dylib` на macOS, плюс библиотеки FFmpeg), `include/`
(`mpv/client.h`, `mpv/render*.h` и заголовки FFmpeg), `lib/pkgconfig/` (перемещаемые `.pc` через
`${pcfiledir}`), `share/licenses/` и `BUILDINFO.txt` (версии, SHA-256, патчи, список возможностей
mpv, опции meson, строка `configure` FFmpeg). Каталоги `.cache/`, `build/`, `out/` в git не попадают.

Переменные окружения: `PA_FF_JOBS`, `PA_MPV_CACHE`, `PA_MPV_WORK`, `PA_MPV_OUT`,
`PA_MPV_EXTRA_FLAGS` и `PA_FF_EXTRA_FLAGS` (дополнительные опции тоже проходят лицензионную
проверку), `ANDROID_NDK_HOME`, `PA_FF_ANDROID_API` (по умолчанию 24), `PA_FF_MACOS_MIN`.

Linux-сборка делается на Ubuntu 24.04 (glibc 2.39) — как и Flutter-приложение в R01-REL, — поэтому
работает на дистрибутивах с glibc ≥ 2.39. Для более старых систем — Flatpak (PKG-задачи).

## Лицензионная проверка

Сборка падает, если:

1. в опциях mpv нет `-Dgpl=false`, есть `-Dgpl=true` или включена GPL-возможность
   (`assert_mpv_lgpl_flags`, до сборки зависимостей);
2. в `config.h` mpv `HAVE_GPL` не равен 0, в `CONFIGURATION` нет `-Dgpl=false` или в списке
   возможностей (`FULLCONFIG`) есть GPL-возможность — сразу после `meson setup` mpv;
3. FFmpeg не проходит гейт [`tools/ffmpeg/check-license.sh`](../ffmpeg/README.md#лицензионная-проверка)
   (`LGPL version 2.1 or later`, без `--enable-gpl/nonfree/version3`);
4. libmpv в артефакте не содержит строку `-Dgpl=false` или содержит `-Dgpl=true`, либо в ней нет
   списка возможностей из `BUILDINFO.txt` (так проверяется, что бинарник соответствует проверенной
   конфигурации), либо какая-то библиотека артефакта ссылается на GPL/nonfree-библиотеку
   (`librubberband`, `libdvdnav`, `libcdio`, `libjack`, `libx264` и т. д.);
5. для нативного таргета — `check_libmpv.c`, слинкованный с артефактом: `mpv_client_api_version()`
   совпадает с заголовками, `mpv_create()`/`mpv_initialize()` работают, свойство
   `mpv-configuration` содержит `-Dgpl=false`; плюс `check_license.c` из `tools/ffmpeg`.

Отдельно: `tools/mpv/check-license.sh --config <build/mpv>`, `--artifact <каталог>` или `--run <каталог>`.
Гейт релиза R01-REL (`packaging/app/android/check-native-licences.sh`) ищет в `libmpv.so`
строку `-Dgpl=false` — наша сборка её содержит.

## Golden-кадры субтитров

`tests/subtitles/` (PLAY-006): `media.py` делает тестовые файлы (ASS со стилями, `\pos`, `\frz`,
`\fad` и караоке и вложенным шрифтом; PGS, вмуксированный FFmpeg; та же дорожка как VobSub), а
`golden.py` открывает их в собранной libmpv через программный render API (без GPU и дисплея) и
сравнивает кадры с `tests/subtitles/testdata/golden/*.png`:

```bash
python3 tools/mpv/tests/subtitles/media.py /tmp/subs        # нужен любой ffmpeg и DejaVu Sans
python3 tools/mpv/tests/subtitles/golden.py --lib tools/mpv/out/linux-x86_64/lib/libmpv.so.2 --media /tmp/subs
# после осознанного изменения рендера: тот же вызов с --update, новые PNG — в коммит
```

CI выполняет это в `libmpv.yml` для `linux-x86_64`; при расхождении фактические кадры и карты
отличий сохраняются артефактом `subtitle-golden-diff`.

## Как media_kit берёт нашу libmpv

media_kit (Dart) загружает libmpv через FFI: сначала путь из `MediaKit.ensureInitialized(libmpv: …)`,
затем переменная `LIBMPV_LIBRARY_PATH`, затем имена по умолчанию (`libmpv.so`, `libmpv.so.2` на
Linux; `libmpv.so` на Android; `libmpv-2.dll` на Windows; `Mpv.framework/Mpv` на macOS).

### Linux (AppImage, tar.gz)

`media_kit_libs_linux` своей libmpv не содержит, а плагин `media_kit_video` линкуется с libmpv
через `pkg-config mpv` во время `flutter build linux`.

1. Сборка приложения — с нашими заголовками и `.pc`:
   `PKG_CONFIG_PATH=<libmpv-linux-x86_64>/lib/pkgconfig flutter build linux --release`.
2. Упаковка — хук перед сборкой tar.gz/AppImage:
   `tools/mpv/bundle.sh linux <libmpv-linux-x86_64> build/linux/x64/release/bundle`.
   Он кладёт `libmpv.so.2` и `libav*/libsw*` в `bundle/lib/`, лицензии и `BUILDINFO.txt` — в
   `bundle/licenses/libmpv/`, и ставит `RUNPATH=$ORIGIN` у `libmedia_kit_video_plugin.so`
   (нужен `patchelf`), чтобы плагин взял libmpv из бандла, а не из системы. У самой `libmpv.so.2`
   `RUNPATH=$ORIGIN` задан при сборке, у библиотек FFmpeg его ставит `bundle.sh` — всё находится рядом.
   В `mpv.pc` артефакта нет `Requires.private` (libass, libplacebo и libdisplay-info вшиты в
   libmpv и в артефакт не входят), поэтому `pkg-config mpv` работает без `-dev`-пакетов.
3. Dart-сторона должна открыть **ту же** библиотеку, иначе при установленной системной `libmpv`
   по имени `libmpv.so` загрузится вторая копия. Достаточно одного из двух:
   `MediaKit.ensureInitialized(libmpv: '<каталог исполняемого файла>/lib/libmpv.so.2')` в `pa_player`
   (если файл существует) или `export LIBMPV_LIBRARY_PATH="$APPDIR/usr/lib/kinolune/lib/libmpv.so.2"`
   в `AppRun` и лаунчере tar.gz.

### Android

`media_kit_libs_android_video` скачивает при сборке jar-файлы с `libmpv.so` (LGPL v3, FFmpeg внутри)
и `libmediakitandroidhelper.so`. Наш набор для каждого ABI —
`libmpv.so`, `libavcodec.so`, `libavformat.so`, `libavfilter.so`, `libavutil.so`, `libswresample.so`,
`libswscale.so` и `libmediakitandroidhelper.so` (JNI-хелпер media_kit, MIT, собран из исходников).
Имена без версий, SONAME совпадает с именем файла, сегменты выровнены на 16 КБ (`bundle.sh check-android`).
media_kit на Android вызывает `av_jni_set_java_vm` из `libavcodec.so` — с отдельным FFmpeg патч
media_kit `mpv_lavc_set_java_vm` не нужен.

Замена (PLAY-013): приложение подключает локальную копию пакета
[`clients/flutter/packages/media_kit_libs_android_video`](../../clients/flutter/packages/media_kit_libs_android_video/README.md)
через `dependency_overrides` — Java-часть (регистрация плагина и `MediaKitAndroidHelper`) та же, задачи
`downloadDependencies` нет, а `src/main/jniLibs` наполняет
`tools/mpv/bundle.sh android <пакет>/android/src/main/jniLibs <libmpv-android-arm64-v8a> …`.
Релиз (`release-app.yml`) делает это сам; гейт `packaging/app/android/check-native-licences.sh`
пропускает APK, только если в каждом ABI лежит этот набор, `libmpv.so` собран с `-Dgpl=false` без
вшитого FFmpeg, а FFmpeg — `LGPL version 2.1 or later`.

### Windows и macOS

Windows: `bin/libmpv-2.dll` и DLL FFmpeg кладутся рядом с `.exe` — media_kit найдёт их по имени.
macOS (PKG-019): media_kit ищет `Mpv.framework/Mpv`. [`packaging/app/macos/mpv-frameworks.sh`](../../packaging/app/macos/mpv-frameworks.sh)
делает из артефактов `macos-arm64` и `macos-x86_64` universal-фреймворки `Mpv`, `Avcodec`, `Avfilter`, `Avformat`,
`Avutil`, `Swresample`, `Swscale` для локального пакета `media_kit_libs_macos_video`; подробности —
[`packaging/app/macos/README.md`](../../packaging/app/macos/README.md).

## Исходники для соответствия LGPL

`tools/mpv/build.sh sources` собирает `out/project_alpha-libmpv-sources-<версия mpv>.tar.xz`:
оригинальные архивы всех компонентов (FFmpeg и его зависимостей тоже, а также закреплённый релиз MoltenVK для Apple-целей) с `SHA256SUMS`, оба рецепта
(`tools/ffmpeg`, `tools/mpv`) с патчами — всё, чтобы пересобрать библиотеки и перелинковать
приложение. CI выкладывает архив артефактом `libmpv-sources`; к релизам его прикладывает CI-011.

## Статус проверки

CI — [`.github/workflows/libmpv.yml`](../../.github/workflows/libmpv.yml) (PR и push в `main` при
изменениях в `tools/mpv/` или `tools/ffmpeg/`, плюс ручной запуск):

| Job | Где | Проверки |
|---|---|---|
| `linux-x86_64`, `windows-x86_64` | `ubuntu-24.04`, Docker-образ | статическая; для Linux ещё `check_libmpv` и `check_license` на раннере |
| `android-arm64-v8a`, `android-armeabi-v7a`, `android-x86_64` | `ubuntu-24.04`, NDK r28c | статическая + `bundle.sh check-android` |
| `macos-arm64`, `macos-x86_64` | `macos-15` | статическая; для `macos-arm64` ещё `check_libmpv` |
| `Sources and GPL canary` | `ubuntu-24.04` | `-Dgpl=true`, `-Dx11`, `-Ddvdnav`, `-Drubberband`, `-Djack` и FFmpeg `--enable-gpl` роняют сборку; GPL-`config.h` не проходит `--config`; архив исходников |

- Сборка называется по хэшу обоих рецептов и тулчейна (`tools/ci/prebuilt.sh key libmpv <target>`,
  CI-008, ADR-0119). Job ищет её в `actions/cache`, затем в ассетах релиза `prebuilt` и только потом
  собирает; лицензионная проверка выполняется всё равно. Артефакты `libmpv-<target>` хранятся 7 дней.
- `release-app.yml` вызывает этот workflow (`workflow_call`, `release: true`) и кладёт артефакты в
  APK и Linux-бандл (PLAY-013). Push в `main` запускает `prebuilt.yml`: он вызывает `ffmpeg.yml` и
  этот workflow и загружает новые сборки и `libmpv-sources-<рецепт>.tar.xz` в релиз `prebuilt`,
  откуда их берут ветки, теги, форки и тесты `pa-player-io` в `rust.yml`.
- PLAY-013 проверено на сервере сборки: release-APK (split и universal) с нашим набором проходят
  гейт лицензий; Linux-бандл и AppImage собраны с `PKG_CONFIG_PATH` на артефакт (Ubuntu 24.04),
  плагин media_kit_video берёт `lib/libmpv.so.2` из бандла. На эмуляторе Android 14 (x86_64)
  пример `pa_player` загрузил наши `libmpv.so`/JNI-хелпер и открыл MKV (H.264 1280×720,
  `VideoOutputManager.setSurfaceSize 1280 720`), после чего упал сам процесс эмулятора
  (swiftshader/guest GPU на сервере без дисплея).
- Не проверено: воспроизведение на реальном Android-устройстве, DLL на реальной Windows
  (PLAY-AND-007).
- libdovi (PLAY-014) собрана для всех 12 целей: см. раздел о libdovi выше и `BUILDINFO.txt`
  (`static inside libmpv: libdovi …`, `libplacebo features: … libdovi`).

## Обновление версий

Поменять версию, URL и SHA-256 в `versions.sh` одним коммитом, пересобрать хотя бы `linux-x86_64`,
проверить, что патчи применяются. mpv требует минимальную версию libplacebo (`meson.build`).
