# ADR-NNNN: Мост ByteSource для Apple-движков — libmpv через `stream_cb`, свой движок через AVIO, AVPlayer через `pa-proxy`

- **Статус:** Предложен
- **Дата:** 2026-12-03
- **Решают:** владелец проекта (поручил решать по правилу «максимально просто для клиента»), мейнтейнер
- **Связано:** `PLAY-APL-003`; ADR-0013, ADR-0038, ADR-0127, ADR-0180, ADR-0211; `PLAY-APL-001`, `PLAY-APL-002`, `PLAY-APL-005`, `NET-007`, `NET-008`; `docs/research/02` §4

## Контекст и проблема

ROADMAP PLAY-APL-003: «ByteSource → AVIO (libmpv, свой движок) и pa-proxy для AVPlayer». Done when: файл с SMB играет во всех трёх движках.

Как сетевые файлы попадают в плееры сейчас (ADR-0038): приложение получает от ядра URL loopback-прокси `http://127.0.0.1:<порт>/<токен>/<источник>/<путь>` и отдаёт его любому движку. На Android Media3 сначала спрашивает ядро `stream_open(url)` и читает файл напрямую, без сокета; HTTP — запасной путь (ADR-0127). На Apple `MPVEngine` (PLAY-APL-001) и `AVPlayerEngine` (PLAY-APL-002) пока читают этот URL только по HTTP, а свой движок (PLAY-APL-005) ещё не написан.

Нужно решить для каждого из трёх Apple-движков, как он читает файл источника, не узнавая пароля и не дублируя менеджер источников.

## Факторы решения

- Для клиента ничего не меняется: тот же `streamUri`, никакого нового API.
- Пароль только в ядре; один `Opener` прокси и один кэш открытых файлов (как в ADR-0127).
- Любой протокол `pa-vfs` (SMB, WebDAV, SFTP/FTP, DLNA, будущий NFS) без кода под протокол в Swift.
- Если прямой путь недоступен — воспроизведение всё равно работает через прокси.
- LGPL: никаких новых библиотек; FFmpeg и libmpv — только наши LGPL-2.1-сборки (PLAY-APL-013).

## Решение

### Ядро

- `pa-proxy::is_local(url)` — тот же поиск прокси по порту и токену, что у `open_local`, но без открытия файла. Дёшево: только реестр прокси процесса.
- `pa-ffi`: UniFFI-функция `stream_is_local(url) -> bool` рядом с `stream_open` (ADR-0127). Аддитивно, API FRB не меняется.

### `AlphaPlayerKit`

- `PositionalByteSource` — файл с размером и позиционным чтением; `CoreByteSource` ядра ему соответствует, тесты подставляют свои.
- `ByteSourceResolver` — «как движок находит файл по URI»: `isLocal` и `open`. `.core` — `stream_is_local`/`stream_open` этой копии ядра; `.disabled` — всегда HTTP.
- `CoreByteStream` — последовательное чтение с позицией поверх `PositionalByteSource`, как его хотят демуксеры: блоки по 512 КиБ за вызов в ядро (как `CoreDataSource` на Android; каждый вызов UniFFI копирует), мелкие чтения отдаются из последнего блока; `seek`, `cancel` с любого потока, пустой ответ до конца файла — ошибка.

### libmpv (`MPVEngine`)

- Свой протокол `pa-core://` через `mpv_stream_cb_add_ro` (`<mpv/stream_cb.h>` есть в модуле `Libmpv` нашей сборки). Перед каждой загрузкой движок спрашивает `isLocal(uri)`: да — mpv получает `pa-core://<исходный URI>`, и колбэки (`read`, `seek`, `size`, `cancel`, `close`) читают `CoreByteStream`; нет — URI уходит в mpv как раньше (HTTP к прокси, `file://`, сторонние URL).
- `MPVEngineConfiguration.byteSources` (по умолчанию `.core`) — точка подмены для тестов и отключения.
- Ошибка открытия из ядра («нет файла», «нет доступа», «таймаут») попадает в `EngineError.Source` вместе с «loading failed» mpv.
- Решение «прямо или HTTP» принимается до `loadfile`, потому что у mpv нет запасного пути внутри протокола. Поэтому нужна дешёвая проверка `stream_is_local`, а не пробное `stream_open` на очереди движка (открытие файла с SMB может занять секунды).

### Свой движок (FFmpeg → VideoToolbox, PLAY-APL-005)

- `CoreAVIO`: колбэки `read_packet` и `seek` для `avio_alloc_context` поверх `CoreByteStream` (C-типы из `avio.h`, без импорта заголовков FFmpeg в пакет, пока движка нет): `AVERROR_EOF` в конце, `AVSEEK_SIZE` → размер, `SEEK_SET`/`SEEK_CUR`/`SEEK_END`, `AVSEEK_FORCE` игнорируется, `AVERROR(EIO)` при ошибке источника, `AVERROR_EXIT` после `cancel()` (у custom I/O нет `interrupt_callback`). `retain`/`release` — время жизни `opaque`. Подключение — задача PLAY-APL-005: тот же `ByteSourceResolver` решает, открыть ли URI через AVIO или отдать URL в `avformat_open_input`.

### AVPlayer (`AVPlayerEngine`)

- Читает URL прокси по HTTP, как и сейчас: это и есть запасной путь, а для AVPlayer — основной. `AVAssetResourceLoaderDelegate` со своей схемой не берём: AVFoundation вызывает его только для файлов, которые и так играют по HTTP (MP4/MOV/HLS), прокси уже отдаёт Range, а делегат ломает AirPlay-видео (приёмник не может открыть свою схему) и HLS-ключи без выигрыша в скорости.
- ATS: приложения с `AVPlayerEngine` объявляют `NSAppTransportSecurity` → `NSAllowsLocalNetworking = true` (только локальные адреса; остальное под ATS). tvOS-приложение — в `TVApp/project.yml`; приложению Kinolune на iOS/macOS понадобится то же, когда плагин начнёт выбирать AVPlayer.

### Одна копия ядра

Как на Android (ADR-0127): прямой путь работает, когда UniFFI-привязки (`PACore`, `libpa_ffi.a`) и прокси живут в одной копии ядра. В tvOS-приложении это так — ядро одно. Во Flutter-приложении прокси запускает FRB (`pa_frb`), а плагин `pa_player_apple` линкует свою копию `PACore`: `stream_is_local` вернёт `false`, и libmpv читает через прокси, как раньше. Свести две копии в одну (FRB-библиотека экспортирует UniFFI-символы `pa-ffi`, как на Android) — отдельная задача при подключении плагина к приложению.

Поэтому плагин `pa_player_apple` явно передаёт `byteSources: .disabled`: пока копий две, прямой путь там не включается вовсе (не тратится даже вызов `stream_is_local`). Включить его — часть той же задачи о единой копии.

### Ни один вызов ядра не вешает плеер

`stream_open` и каждое чтение блока выполняются на отдельном потоке; поток mpv ждёт их не дольше `ByteSourceResolver.timeout` (по умолчанию 60 с, как сетевой таймаут mpv). По истечении mpv получает ошибку (`-1` из `read_fn`, ошибку загрузки из `open_fn`), поток остаётся «проваленным» и больше не зовёт ядро; `cancel_fn` будит ждущее чтение сразу. Зависший вызов ядра доигрывает в фоне, его байты отбрасываются — так застрявший SMB-сервер или URL, который копия ядра считает своей, но не обслуживает, дают ошибку воспроизведения, а не зависание.

## Рассмотренные варианты

1. **Пробное `stream_open` перед загрузкой.** Не меняет ядро, но открывает файл на очереди движка (секунды на SMB) и дважды. Отклонено в пользу `stream_is_local`.
2. **Rust-адаптер `pa-player-io` (`MpvProtocol`, `AvioSource`) через новый C ABI.** Код уже есть (NET-008), но UniFFI не передаёт C-указатели на функции; понадобился бы второй, ручной C-интерфейс к ядру и отдельный реестр источников. Swift-адаптер поверх уже экспортированного `CoreByteSource` — 200 строк и без нового ABI.
3. **Всё через HTTP (`pa-proxy`).** Работает уже сейчас, но оставляет лишний сокет и HTTP-разбор на каждый диапазон для libmpv и своего движка и не выполняет задачу.
4. **`AVAssetResourceLoaderDelegate` для AVPlayer.** См. выше: AirPlay и HLS, без выигрыша.

## Последствия

- Хорошо: клиенту ничего не нужно знать — тот же URL; прямой путь там, где он возможен, прокси там, где нет.
- Хорошо: все протоколы `pa-vfs` сразу; пароль не покидает ядро.
- Хорошо: колбэки AVIO готовы и проверены до появления своего движка.
- Плохо: прямой путь во Flutter-приложении требует одной копии ядра (пока не так).
- Плохо: данные копируются через UniFFI (`Vec<u8>` → `Data`) блоками по 512 КиБ; в release-сборке ядра на Android это не было узким местом (ADR-0127), на Apple не измерено.
- Нейтрально: AVPlayer по-прежнему ходит через loopback HTTP.

## Не проверено

- Ничего из Swift не собиралось на macOS/Xcode: тесты прошли только в Linux-прогоне (`scripts/linux-dev-test.sh`, libmpv дистрибутива). `mpv_stream_cb_*` на нашей сборке libmpv для iOS/tvOS/macOS, ATS на устройстве — не проверены.
- Done when «файл с SMB играет во всех трёх движках»: SMB на Apple-устройствах не проверен; своего движка ещё нет (PLAY-APL-005).
- Скорость прямого пути на Apple против прокси.

## Ссылки

- `core/crates/pa-proxy/src/local.rs`, `core/crates/pa-ffi/src/streams.rs`
- `clients/apple/AlphaPlayerKit/Sources/AlphaPlayerKit/{CoreByteStream,MPVCoreStreamProtocol,CoreAVIO}.swift`
- Тесты: `pa-proxy/tests/proxy.rs` (`is_local_matches_open_local_without_opening`), `pa-ffi` `streams::tests`, `AlphaPlayerKitTests/{CoreByteStreamTests,MPVCoreStreamTests}.swift`
