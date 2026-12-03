<!-- SPDX-License-Identifier: MPL-2.0 -->
# ADR-0201. libdovi в LGPL-сборке libmpv: статически внутри libplacebo, Rust из рецепта

- **Статус:** Принят
- **Дата:** 2026-12-02
- **Задача:** PLAY-014
- **Связано:** PLAY-002 (LGPL libmpv, `tools/mpv`), [ADR-0003](0003-native-player-surfaces-engines.md) (движки), [ADR-0119](0119-prebuilt-ffmpeg-libmpv.md) (prebuilt по хэшу рецепта), [ADR-0183](0183-apple-lgpl21-libmpv-xcframeworks.md) (Apple-цели), исследование [02 §2.2, §3.1](../research/02-client-stack-playback.md)

## Контекст

libplacebo делает reshaping Dolby Vision (профили 5 и 8) своим кодом (`-Ddovi`): FFmpeg 9 разбирает RPU и отдаёт кадр с `AVDOVIMetadata`. Покадровую яркость сцены (блок L1: `max_pq`, `avg_pq`), по которой работает тон-маппинг libplacebo, mpv получает двумя путями (`video/mp_image.c`): из `AVDOVIMetadata` FFmpeg (`pl_map_avdovi_metadata`, libavutil ≥ 59.12) и из сырого RPU через `pl_hdr_metadata_from_dovi_rpu()` — а эта функция без libdovi (C API крейта `dolby_vision` из dovi_tool, MIT, Rust) пустая. ROADMAP (PLAY-014, исследование 02 §2.2) требует libdovi во всех сборках libmpv, как у эталонных плееров на libplacebo.

Проверка этой задачи показала: на нашем стеке (FFmpeg 9.0.2, mpv 0.42, libplacebo 7.387) L1 профилей 5 и 8.1 доходит до `video-params/max-pq-y` и **без** libdovi — FFmpeg разбирает те же блоки. libdovi даёт второй, независимый разбор RPU (его же использует dovi_tool), который mpv применяет поверх данных FFmpeg; выигрыш — на RPU, которые парсер FFmpeg понимает хуже (новые версии CM, редкие блоки), и в независимости от версии FFmpeg.

Ограничения: libmpv — LGPL-2.1+, в клиенты нельзя GPL; сборка должна идти на всех 12 целях `tools/mpv` (Linux x86_64/arm64, Windows, Android ×3, macOS ×2, iOS, tvOS и симуляторы) в Docker-образе и на раннерах GitHub, воспроизводимо и с проверкой хэшей; tvOS у Rust — tier 3 (нет готовой std).

## Решение

1. **libdovi — статическая библиотека внутри libplacebo, а значит внутри libmpv.** cargo-c (`cargo cinstall --library-type staticlib --features capi`) кладёт `libdovi.a`, `<libdovi/rpu_parser.h>` и `dovi.pc` в префикс зависимостей цели; libplacebo собирается с `-Dlibdovi=enabled` и тянет её через `Requires.private`. Отдельной `.so`/`.dll`/`.dylib` нет: состав файлов артефакта и упаковка приложений не меняются.
2. **Источник и закрепление.** Крейт `dolby_vision` 3.4.0 берётся с `static.crates.io` по SHA-256 из `versions.sh`, как любой другой tarball рецепта. В крейте лежит `Cargo.lock` апстрима, сборка идёт с `--locked`: каждая Rust-зависимость закреплена контрольной суммой crates.io.
3. **Rust-тулчейн — из рецепта, в дерево сборки.** `tools/mpv/lib/rust.sh` ставит rustup (`rustup-init` по SHA-256) с той же версией Rust, что `rust-toolchain.toml` (1.99.0), и cargo-c (готовые бинарники релиза по SHA-256) в `$PA_MPV_WORK/rust`, не трогая `~/.cargo` пользователя. Docker-образы и раннеры не меняются; версия тулчейна входит в хэш рецепта (prebuilt, ADR-0119).
4. **tvOS (tier 3).** std собирается из `rust-src` того же стабильного тулчейна (`-Zbuild-std=std,panic_abort` через `RUSTC_BOOTSTRAP=1`) — без nightly.
5. **Изоляция рантайма Rust.** Linux уже линкует libmpv с `--exclude-libs,ALL`; на Android добавлен `--exclude-libs,libdovi.a`, чтобы символы std из libdovi не пересекались с Rust-библиотекой приложения (pa-frb). Windows экспортирует только API mpv (`.def`), Apple — двухуровневое пространство имён.
6. **Гейт лицензий.** Сборка собирает `share/licenses/libdovi-crates.txt` (крейт, версия, SPDX-лицензия — только обычные зависимости для этой цели, без dev/build/proc-macro) и тексты лицензий (`libdovi-crates-LICENSES.txt`, у крейтов без файла — стандартный текст MIT с авторами) плюс лицензию std Rust. `check-license.sh --artifact` падает, если libdovi нет в `BUILDINFO.txt`, libplacebo собран без неё, её нет в бинарнике libmpv или хоть один крейт не разрешим только пермиссивными лицензиями (MIT, Apache-2.0, BSD, Zlib, ISC, Unicode, …; GPL/LGPL/MPL не проходят). CI проверяет, что гейт отвергает GPL-крейт.
7. **Проверки.** `check_libdovi.c` (на целях, которые запускаются на машине сборки: Linux, macOS arm64) прямо в сборке гоняет через статическую libdovi те же вызовы, что libplacebo: генерирует RPU профилей 5 и 8.1 с известным L1, пишет NAL UNSPEC62 и разбирает `dovi_parse_unspec62_nalu()`. `tools/mpv/tests/dovi`: синтетические сэмплы профилей 5 и 8.1 (testsrc2 + RPU из JSON через dovi_tool, по две сцены с разным L1; только наш контент, без материалов Dolby); `check_dovi.py` проигрывает их в libmpv (`vo=null`) и требует, чтобы `video-params/max-pq-y`/`avg-pq-y` дали значения обеих сцен — проверка всего пути DV до параметров тон-маппинга (шаг CI на Linux).

## Рассмотренные варианты

- **Не подключать libdovi** (оставить встроенный reshaping): DV играет, но тон-маппинг без яркости сцен — хуже, чем у конкурентов на том же libplacebo.
- **Собирать libdovi обычным `cargo build` и писать `.pc`/заголовок руками:** повторяет cargo-c (cbindgen, `native-static-libs`) и ломается при обновлении крейта; ROADMAP прямо называет cargo-c.
- **Rust в Docker-образ:** не покрывает раннеры Android и macOS, где образа нет; один путь установки через `rust.sh` проще.
- **Разделяемая libdovi:** лишний файл в каждом бандле (APK, xcframework, AppImage) без выигрыша — libdovi нужна только libplacebo.
- **Nightly для tvOS:** второй тулчейн ради одной цели; `build-std` на закреплённом стабильном rust-src даёт то же.

## Последствия

- libmpv растёт на ~0,65 МБ кода (Linux x86_64: `.text` 5,30 → 5,92 МБ; файл без strip — 6,4 → 8,6 МБ за счёт таблицы символов Rust), сборка каждой цели — на ~1 мин дольше (установка тулчейна и компиляция крейта); при попадании в prebuilt — без изменений. Windows DLL дополнительно импортирует `api-ms-win-core-synch-l1-2-0.dll` (std Rust, есть с Windows 8).
- Если владелец решит, что второй разбор RPU не стоит этого размера, откат — одна строка (`-Dlibdovi=disabled`) и удаление `build_libdovi`; тесты `tests/dovi` останутся полезны (они проверяют путь DV и без libdovi).
- Новые лицензии в бандлах: MIT/Apache-2.0/Zlib/Unicode-3.0 крейтов и std Rust — только тексты в `licenses/libmpv/`, никаких условий сверх уведомления.
- Обновление libdovi: версия и SHA-256 в `versions.sh`, затем гейт сам проверит лицензии нового дерева зависимостей.
- Товарные знаки Dolby не используются: ни в интерфейсе, ни в ассетах; в коде и документах — только технические названия формата и библиотек.
