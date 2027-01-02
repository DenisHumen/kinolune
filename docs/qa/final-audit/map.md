<!-- SPDX-License-Identifier: MPL-2.0 -->
# Карта финального аудита

> Задача QA-021. По этой карте идут QA-022…QA-027: проверка всего проекта перед 1.0.

Строка описывает каталог (`путь/`) или файлы по образцу (`путь/*.rs`). Каждый файл репозитория принадлежит одной строке, самой точной из подходящих. Список всех файлов с их строкой: `python3 tools/qa/audit_map.py files`.

**Отметки.** `—`: ещё не проверено. `·`: этой проверки здесь не нужно. Проверено: короткий номер коммита из main, на котором смотрели, например `1384e04d4`. Отметку ставят в PR задачи аудита, и ставят её на всю строку. Если код потом изменился, `audit_map.py stale` назовёт файлы, которые надо посмотреть снова.

| Колонка | Что значит | Задача |
|---|---|---|
| Качество | код прочитан: ошибки, гонки, утечки, тайм-ауты, тесты | QA-022 |
| Улучшено | находки P0 и P1 исправлены | QA-023 |
| Безопасность | атаковано по списку | QA-024 |
| Уязвимости | найденное закрыто и перепроверено | QA-025, QA-026 |
| Живые тесты | после всех правок проверено в настоящем приложении | QA-027 |

**Новый каталог.** Новый крейт, пакет или раздел без строки CI не пропустит: добавьте строку с назначением. Новый файл в уже описанном каталоге ничего не требует. Как разбить большую строку: добавить более точные, они важнее общей.

## Ядро (Rust)

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `core/crates/pa-achievements/` | Достижения на устройстве: условия, прогресс, выдача | — | — | — | — | — |
| `core/crates/pa-ai/` | Единственный шов для функций ИИ; по умолчанию выключено | — | — | — | — | — |
| `core/crates/pa-anime-mappings/` | Соответствие номеров аниме между базами | — | — | — | — | — |
| `core/crates/pa-audio/` | Свой музыкальный движок: декодирование, без пауз, вывод | — | — | — | — | — |
| `core/crates/pa-away/` | Серверы вне дома | — | — | — | — | — |
| `core/crates/pa-cloud/` | Облачные хранилища как источники: MEGA, Google Drive и другие | — | — | — | — | — |
| `core/crates/pa-discovery/` | Поиск серверов и папок в домашней сети (mDNS) | — | — | — | — | — |
| `core/crates/pa-disc-drive/` | Диск в приводе: Windows, Linux, macOS | — | — | — | — | — |
| `core/crates/pa-dlna/` | Серверы DLNA как источник | — | — | — | — | — |
| `core/crates/pa-dsd/` | Музыка DSD: PCM и DoP | — | — | — | — | — |
| `core/crates/pa-endpoints/` | Адреса наших служб в одном месте | — | — | — | — | — |
| `core/crates/pa-ffi/` | Мост ядра для Kotlin и Swift | — | — | — | — | — |
| `core/crates/pa-flavor/` | Сборки store и full | — | — | — | — | — |
| `core/crates/pa-frb/` | Мост ядра для Flutter | — | — | — | — | — |
| `core/crates/pa-imagecache/` | Кэш обложек и кадров на диске | — | — | — | — | — |
| `core/crates/pa-iroh/` | Доступ к своему серверу вне дома | — | — | — | — | — |
| `core/crates/pa-jellyfin/` | Клиент Jellyfin и Emby | — | — | — | — | — |
| `core/crates/pa-jobs/` | Очередь фоновых заданий, переживает перезапуск | — | — | — | — | — |
| `core/crates/pa-lan-probe/` | Поиск в сети помимо mDNS: Windows, Plex, Jellyfin | — | — | — | — | — |
| `core/crates/pa-log/` | Локальные журналы, скрытие личных данных, отчёт о сбое | — | — | — | — | — |
| `core/crates/pa-lyrics/` | Тексты песен | — | — | — | — | — |
| `core/crates/pa-metadata/` | Клиенты баз: TMDB, AniList, MusicBrainz и другие | — | — | — | — | — |
| `core/crates/pa-model/` | Основные типы данных ядра | — | — | — | — | — |
| `core/crates/pa-nextcloud/` | Nextcloud и ownCloud | — | — | — | — | — |
| `core/crates/pa-offline/` | Копии фильмов на устройстве | — | — | — | — | — |
| `core/crates/pa-pairing/` | Связывание устройств кодом или QR, ключи семьи | — | — | — | — | — |
| `core/crates/pa-playback/` | Выбор движка, сеанс просмотра и прогресс | — | — | — | — | — |
| `core/crates/pa-player-io/` | Чтение источников для FFmpeg и mpv | — | — | — | — | — |
| `core/crates/pa-plex/` | Клиент Plex | — | — | — | — | — |
| `core/crates/pa-plus-token/` | Подписанные пропуска Kinolune+ | — | — | — | — | — |
| `core/crates/pa-probe/` | Разбор контейнера: кодеки, HDR, дорожки | — | — | — | — | — |
| `core/crates/pa-proxy/` | Местный HTTP-сервер для плееров, которым нужен адрес | — | — | — | — | — |
| `core/crates/pa-recognition/` | Распознавание фильмов и серий по имени файла | — | — | — | — | — |
| `core/crates/pa-remote/` | Клиент своего сервера Kinolune | — | — | — | — | — |
| `core/crates/pa-remote-config/` | Подписанная удалённая настройка и аварийные выключатели | — | — | — | — | — |
| `core/crates/pa-runtime/` | Среда исполнения ядра, каталоги, настройки | — | — | — | — | — |
| `core/crates/pa-scanner/` | Обход папок и поиск изменений | — | — | — | — | — |
| `core/crates/pa-scrobble/` | Last.fm и ListenBrainz | — | — | — | — | — |
| `core/crates/pa-secrets/` | Хранилище паролей и ключей | — | — | — | — | — |
| `core/crates/pa-server-notice/` | «Найден новый сервер»: поиск и уведомление | — | — | — | — | — |
| `core/crates/pa-skip/` | Поиск заставок и титров | — | — | — | — | — |
| `core/crates/pa-smb2/` | Обёртка libsmb2 | — | — | — | — | — |
| `core/crates/pa-sources/` | Менеджер источников и их паролей | — | — | — | — | — |
| `core/crates/pa-storage/` | Место на диске, сроки хранения, корзина | — | — | — | — | — |
| `core/crates/pa-subsonic/` | Клиент Subsonic | — | — | — | — | — |
| `core/crates/pa-sync/` | Синхронизация между устройствами | — | — | — | — | — |
| `core/crates/pa-trailers/` | Выбор трейлера | — | — | — | — | — |
| `core/crates/pa-trakt/` | Клиент Trakt | — | — | — | — | — |
| `core/crates/pa-translate/` | Перевод названий на устройстве | — | — | — | — | — |
| `core/crates/pa-trickplay/` | Кадры при перемотке | — | — | — | — | — |
| `core/crates/pa-twitch/` | Twitch: API, вход, выбор воспроизведения | — | — | — | — | — |
| `core/crates/pa-twitch-archive/` | Загрузка и запись трансляций (сборка full) | — | — | — | — | — |
| `core/crates/pa-twitch-chat/` | Чат Twitch | — | — | — | — | — |
| `core/crates/pa-twitch-live/` | «Канал в эфире» без облака | — | — | — | — | — |
| `core/crates/pa-update/` | Проверка подписи обновлений приложения | — | — | — | — | — |
| `core/crates/pa-vault/` | Хранилище личных файлов на сервере: замки, права, шифрование | — | — | — | — | — |
| `core/crates/pa-vfs/` | Общий слой чтения файлов | — | — | — | — | — |
| `core/crates/pa-vfs-ftp/` | FTP и FTPS | — | — | — | — | — |
| `core/crates/pa-vfs-http/` | Видео по обычной ссылке | — | — | — | — | — |
| `core/crates/pa-vfs-nfs/` | NFS | — | — | — | — | — |
| `core/crates/pa-vfs-sftp/` | SFTP | — | — | — | — | — |
| `core/crates/pa-vfs-smb/` | SMB: общие папки Windows и NAS | — | — | — | — | — |
| `core/crates/pa-vfs-webdav/` | WebDAV | — | — | — | — | — |
| `core/crates/pa-catalog/` | Медиатека клиента: сканирование, распознавание, данные из баз | — | — | — | — | — |
| `core/crates/pa-catalog/tests/` | Тесты медиатеки | — | — | · | · | · |
| `core/crates/pa-library/` | Хранение медиатеки в SQLite | — | — | — | — | — |
| `core/crates/pa-library/migrations/` | Миграции базы: выпущенную менять нельзя | — | — | — | — | — |
| `core/crates/pa-twitch/tests/` | Тесты и записанные ответы Twitch | — | — | · | · | · |
| `core/crates/.gitkeep` | Пустой файл | · | · | · | · | · |
| `core/fuzz/` | Фаззинг разборщиков | — | — | · | · | · |
| `core/AGENTS.md` | Инструкция области | — | — | · | · | · |
| `core/justfile` | Команды области | — | — | · | · | · |

## Приложение Flutter

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `clients/flutter/app/lib/account/` | Вход и учётная запись | — | — | — | — | — |
| `clients/flutter/app/lib/achievements/` | Экран достижений | — | — | — | — | — |
| `clients/flutter/app/lib/billing/` | Оплата | — | — | — | — | — |
| `clients/flutter/app/lib/cast/` | Передача на телевизор | — | — | — | — | — |
| `clients/flutter/app/lib/diagnostics/` | Журналы и отчёт о сбое | — | — | — | — | — |
| `clients/flutter/app/lib/errors/` | Тексты ошибок | — | — | — | — | — |
| `clients/flutter/app/lib/fakes/` | Поддельные данные для демо и тестов | — | — | — | — | — |
| `clients/flutter/app/lib/features/` | Состояние функций и выключатели | — | — | — | — | — |
| `clients/flutter/app/lib/files/` | Обзор файлов источника | — | — | — | — | — |
| `clients/flutter/app/lib/integration/` | Связь экранов с ядром | — | — | — | — | — |
| `clients/flutter/app/lib/l10n/` | Строки интерфейса | — | — | — | — | — |
| `clients/flutter/app/lib/library/` | Медиатека | — | — | — | — | — |
| `clients/flutter/app/lib/network/` | Состояние сети | — | — | — | — | — |
| `clients/flutter/app/lib/notices/` | Уведомления внутри приложения | — | — | — | — | — |
| `clients/flutter/app/lib/offline/` | Загруженное на устройство | — | — | — | — | — |
| `clients/flutter/app/lib/os_update/` | Обновление Kinolune OS из приложения | — | — | — | — | — |
| `clients/flutter/app/lib/personal/` | Подборки для себя | — | — | — | — | — |
| `clients/flutter/app/lib/platform/` | Особенности систем: окна, жесты, уведомления | — | — | — | — | — |
| `clients/flutter/app/lib/plus/` | Kinolune+ | — | — | — | — | — |
| `clients/flutter/app/lib/profiles/` | Профили и PIN | — | — | — | — | — |
| `clients/flutter/app/lib/remote/` | Пульт и управление другим устройством | — | — | — | — | — |
| `clients/flutter/app/lib/review/` | Просьба оценить приложение | — | — | — | — | — |
| `clients/flutter/app/lib/screens/` | Экраны | — | — | — | — | — |
| `clients/flutter/app/lib/services/` | Службы приложения | — | — | — | — | — |
| `clients/flutter/app/lib/shell/` | Каркас: навигация и окно | — | — | — | — | — |
| `clients/flutter/app/lib/sources/` | Источники: добавление и управление | — | — | — | — | — |
| `clients/flutter/app/lib/start/` | Первый запуск | — | — | — | — | — |
| `clients/flutter/app/lib/subtitles/` | Поиск субтитров | — | — | — | — | — |
| `clients/flutter/app/lib/sync/` | Синхронизация | — | — | — | — | — |
| `clients/flutter/app/lib/theme/` | Тема | — | — | — | — | — |
| `clients/flutter/app/lib/trailers/` | Трейлеры | — | — | — | — | — |
| `clients/flutter/app/lib/trakt/` | Trakt | — | — | — | — | — |
| `clients/flutter/app/lib/tv_mode/` | Режим ТВ | — | — | — | — | — |
| `clients/flutter/app/lib/twitch/` | Twitch | — | — | — | — | — |
| `clients/flutter/app/lib/widgets/` | Общие элементы | — | — | — | — | — |
| `clients/flutter/app/lib/*.dart` | Точки входа и сборка приложения | — | — | — | — | — |
| `clients/flutter/app/test/` | Тесты приложения и снимки экранов | — | — | · | · | · |
| `clients/flutter/app/integration_test/` | Тесты на устройстве | — | — | · | · | · |
| `clients/flutter/app/test_driver/` | Запуск тестов на устройстве | — | — | · | · | · |
| `clients/flutter/app/perf/` | Замеры скорости | — | — | · | · | · |
| `clients/flutter/app/tool/` | Вспомогательные скрипты | — | — | · | · | · |
| `clients/flutter/app/assets/` | Картинки, демо и данные | · | · | · | · | · |
| `clients/flutter/app/android/` | Обвязка Android | — | — | — | — | — |
| `clients/flutter/app/ios/` | Обвязка iOS | — | — | — | — | — |
| `clients/flutter/app/macos/` | Обвязка macOS | — | — | — | — | — |
| `clients/flutter/app/darwin/` | Общий код для iOS и macOS | — | — | — | — | — |
| `clients/flutter/app/linux/` | Обвязка Linux | — | — | — | — | — |
| `clients/flutter/app/windows/` | Обвязка Windows | — | — | — | — | — |
| `clients/flutter/app/*` | Настройки проекта и зависимости | — | — | — | — | · |
| `clients/flutter/*` | Рабочее пространство Flutter | — | — | — | — | · |
| `clients/flutter/packages/*` | Пустой файл | · | · | · | · | · |
| `clients/flutter/packages/gamepads_android/` | Геймпады на Android | — | — | — | — | — |
| `clients/flutter/packages/media_kit_libs_android_video/` | Библиотеки mpv для Android | — | — | — | — | — |
| `clients/flutter/packages/media_kit_libs_ios_video/` | Библиотеки mpv для iOS | — | — | — | — | — |
| `clients/flutter/packages/media_kit_libs_macos_video/` | Библиотеки mpv для macOS | — | — | — | — | — |
| `clients/flutter/packages/media_kit_libs_windows_video/` | Библиотеки mpv для Windows | — | — | — | — | — |
| `clients/flutter/packages/media_kit_video/` | Вывод видео mpv, наша копия с правками | — | — | — | — | — |
| `clients/flutter/packages/pa_core/` | Ядро для Dart | — | — | — | — | — |
| `clients/flutter/packages/pa_haptics/` | Вибрация | — | — | — | — | — |
| `clients/flutter/packages/pa_library/` | Экраны и данные медиатеки | — | — | — | — | — |
| `clients/flutter/packages/pa_media_session/` | Кнопки и карточка плеера в системе | — | — | — | — | — |
| `clients/flutter/packages/pa_platform_secrets/` | Хранилище ключей системы | — | — | — | — | — |
| `clients/flutter/packages/pa_player/` | Плеер: движки, управление, музыка, субтитры | — | — | — | — | — |
| `clients/flutter/packages/pa_player/test/` | Тесты плеера | — | — | · | · | · |
| `clients/flutter/packages/pa_player_android/` | Плеер на Android | — | — | — | — | — |
| `clients/flutter/packages/pa_player_apple/` | Плеер на iOS и macOS | — | — | — | — | — |
| `clients/flutter/packages/pa_player_apple_none/` | Заглушка для сборок без него | — | — | — | — | · |
| `clients/flutter/packages/pa_purchases/` | Покупки: общий слой | — | — | — | — | — |
| `clients/flutter/packages/pa_store_billing/` | Покупки: шов магазинов | — | — | — | — | — |
| `clients/flutter/packages/pa_store_billing_native/` | Покупки через StoreKit | — | — | — | — | — |
| `clients/flutter/packages/pa_store_billing_revenuecat/` | Покупки через RevenueCat | — | — | — | — | — |
| `clients/flutter/packages/pa_ui_sounds/` | Звуки интерфейса | — | — | — | — | — |

## Свои плееры и приложения Apple и Android

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `clients/android/audio/` | Вывод звука на Android | — | — | — | — | — |
| `clients/android/display/` | HDR и частота экрана на Android | — | — | — | — | — |
| `clients/android/player/` | Плеер на Media3 | — | — | — | — | — |
| `clients/android/secrets/` | Хранилище ключей Android | — | — | — | — | — |
| `clients/android/*` | Пояснение | · | · | · | · | · |
| `clients/apple/AlphaPlayerKit/` | Свой плеер для Apple | — | — | — | — | — |
| `clients/apple/AudioKit/` | Музыка на Apple | — | — | — | — | — |
| `clients/apple/MPVLGPL/` | Сборка mpv для Apple | — | — | — | — | — |
| `clients/apple/TVApp/` | Приложение для Apple TV | — | — | — | — | — |
| `clients/apple/WatchApp/` | Приложение для часов | — | — | — | — | — |
| `clients/apple/*` | Инструкция и настройки | — | — | — | — | · |
| `clients/desktop/` | Пустой раздел | · | · | · | · | · |

## Сервер

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `server/src/` | Сервер: медиатека, трансляция, устройства | — | — | — | — | — |
| `server/src/auth/` | Вход, токены, устройства | — | — | — | — | — |
| `server/src/sync/` | Синхронизация через сервер | — | — | — | — | — |
| `server/src/transcode/` | Перекодирование | — | — | — | — | — |
| `server/src/twitch/` | Архив Twitch | — | — | — | — | — |
| `server/web/` | Веб-страница сервера | — | — | — | — | — |
| `server/tests/` | Тесты сервера | — | — | · | · | · |
| `server/examples/` | Примеры | — | — | · | · | · |
| `server/*` | Зависимости, журнал изменений, команды | — | — | — | — | · |

## Kinolune OS

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `distro/admin/` | Веб-управление: программа и описание | — | — | — | — | — |
| `distro/admin/internal/auth/` | Вход в админку | — | — | — | — | — |
| `distro/admin/internal/authhelper/` | Проверка пароля через систему | — | — | — | — | — |
| `distro/admin/internal/backup/` | Резервные копии | — | — | — | — | — |
| `distro/admin/internal/btrfslab/` | Учебные диски для тестов | — | — | · | · | · |
| `distro/admin/internal/metrics/` | Нагрузка и температура | — | — | — | — | — |
| `distro/admin/internal/netpolicy/` | Что открыто в сеть | — | — | — | — | — |
| `distro/admin/internal/notify/` | Уведомления | — | — | — | — | — |
| `distro/admin/internal/privhelper/` | Действия с правами root | — | — | — | — | — |
| `distro/admin/internal/samba/` | Общие папки | — | — | — | — | — |
| `distro/admin/internal/server/` | HTTP-сервер админки | — | — | — | — | — |
| `distro/admin/internal/snapshots/` | Снимки и прошлые версии | — | — | — | — | — |
| `distro/admin/internal/storage/` | Диски и хранилища | — | — | — | — | — |
| `distro/admin/internal/system/` | Имя, сеть, время, питание | — | — | — | — | — |
| `distro/admin/internal/tlscert/` | Сертификат | — | — | — | — | — |
| `distro/admin/internal/updproxy/` | Связь со службой обновления | — | — | — | — | — |
| `distro/admin/internal/webui/` | Страницы админки | — | — | — | — | — |
| `distro/admin/tests/` | Проверки в контейнерах | — | — | · | · | · |
| `distro/console/` | Экран сервера в терминале | — | — | — | — | — |
| `distro/console/testdata/` | Записанные ответы и снимки экрана | — | — | · | · | · |
| `distro/console/tests/` | Проверки экрана | — | — | · | · | · |
| `distro/installer/` | Установщик и ISO | — | — | — | — | — |
| `distro/installer/internal/answers/` | Файл ответов | — | — | — | — | — |
| `distro/installer/internal/disks/` | Поиск дисков | — | — | — | — | — |
| `distro/installer/internal/install/` | Разметка и установка | — | — | — | — | — |
| `distro/installer/internal/tui/` | Экраны установщика | — | — | — | — | — |
| `distro/installer/internal/web/` | Установка с телефона | — | — | — | — | — |
| `distro/updated/` | Обновление, откат, постепенная раздача | — | — | — | — | — |
| `distro/desktop/` | Издание Desktop | — | — | — | — | — |
| `distro/server-setup/switch/` | Включение сервера на Desktop, от root | — | — | — | — | — |
| `distro/server-setup/` | Окно «Настройка сервера» | — | — | — | — | — |
| `distro/welcome/` | Первый запуск Desktop и установка программ | — | — | — | — | — |
| `distro/rootfs/etc/` | Настройки системы в /etc | — | — | — | — | — |
| `distro/rootfs/usr/` | Службы и скрипты образа | — | — | — | — | — |
| `distro/i18n/` | Тексты системы на трёх языках | — | — | — | — | · |
| `distro/branding/` | Заставка и логотипы | · | · | · | · | · |
| `distro/keys/` | Открытые ключи подписи образов | · | · | — | — | · |
| `distro/scripts/` | Сборка, подпись и публикация | — | — | — | — | — |
| `distro/tests/` | Проверки образа и в виртуальной машине | — | — | · | · | · |
| `distro/*` | Состав образа и команды | — | — | — | — | · |

## Упаковка и выпуск

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `packaging/app/android/` | Сборка для Android | — | — | — | — | — |
| `packaging/app/apple/` | Общее для Apple | — | — | — | — | — |
| `packaging/app/ios/` | Сборка для iOS | — | — | — | — | — |
| `packaging/app/linux/` | AppImage, deb и rpm | — | — | — | — | — |
| `packaging/app/macos/` | Сборка для macOS | — | — | — | — | — |
| `packaging/app/windows/` | Установщик Windows | — | — | — | — | — |
| `packaging/app/update-test/` | Проверка обновления | — | — | · | · | · |
| `packaging/app/*` | Общие скрипты сборки | — | — | — | — | · |
| `packaging/aur/` | Пакеты AUR | — | — | — | — | — |
| `packaging/winget/` | Манифесты winget | — | — | — | — | — |
| `packaging/homebrew/` | Homebrew | — | — | — | — | — |
| `packaging/linux/` | Пакеты сервера и репозитории | — | — | — | — | — |
| `packaging/server/` | Установка сервера и Docker | — | — | — | — | — |
| `packaging/*` | Команды | — | — | — | — | · |
| `.github/workflows/` | CI и выпуски | — | — | — | — | · |
| `.github/gitleaks/` | Поиск секретов | · | · | — | — | · |
| `.github/ISSUE_TEMPLATE/` | Формы обращений | · | · | · | · | · |
| `.github/DISCUSSION_TEMPLATE/` | Формы обсуждений | · | · | · | · | · |
| `.github/*` | Правила участия, владельцы кода, выпуски | — | — | — | — | · |
| `config/` | Удалённая настройка и открытый ключ | · | · | — | — | · |

## Инструменты

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `tools/anime-mappings/` | Сборка данных об аниме | — | — | — | — | · |
| `tools/bindings/` | Генерация мостов ядра | — | — | — | — | · |
| `tools/bootstrap/` | Подготовка компьютера разработчика | — | — | — | — | · |
| `tools/ci/` | Скрипты CI и свои машины для него | — | — | — | — | · |
| `tools/crates/` | Оценка распознавания | — | — | · | · | · |
| `tools/demo/` | Демо | — | — | · | · | · |
| `tools/desktop-player-spike/` | Опыт с плеером, не входит в продукт | — | — | · | · | · |
| `tools/dev/` | Помощь разработчику | — | — | — | — | · |
| `tools/docs/` | Картинки пошаговых пособий | — | — | — | — | — |
| `tools/ffmpeg/` | Сборка FFmpeg (LGPL) | — | — | — | — | · |
| `tools/flavor/` | Проверка сборок store и full | — | — | — | — | · |
| `tools/hash-dataset/` | Набор хешей | — | — | · | · | · |
| `tools/l10n/` | Проверка переводов | — | — | · | · | · |
| `tools/legal/` | Лицензии и их список | — | — | — | — | · |
| `tools/libsmb2/` | Сборка libsmb2 | — | — | — | — | · |
| `tools/media3-ffmpeg/` | Сборка FFmpeg для Media3 | — | — | — | — | · |
| `tools/mpv/` | Сборка mpv (LGPL) | — | — | — | — | · |
| `tools/qa/` | Проверки и стенды | — | — | · | · | · |
| `tools/recognition-eval/` | Набор для оценки распознавания | — | — | · | · | · |
| `tools/release/` | Выпуск, подпись и публикация | — | — | — | — | · |
| `tools/remote-config/` | Подпись удалённой настройки | · | · | — | — | · |
| `tools/roadmap/` | Список задач | — | — | · | · | · |

## Дизайн, документы и корень

| Путь | Назначение | Качество | Улучшено | Безопасность | Уязвимости | Живые тесты |
|---|---|---|---|---|---|---|
| `design/` | Токены, иконки, шрифты и бренд | · | · | · | · | · |
| `design/flutter/` | Тема и элементы для Flutter | — | — | — | — | · |
| `design/scripts/` | Сборка токенов и картинок | — | — | · | · | · |
| `docs/` | Документы | · | · | · | · | · |
| `docs/api/` | Договоры API: по ним пишут другие | — | — | — | — | · |
| `docs/legal/` | Условия, приватность, лицензии | — | — | — | — | · |
| `docs/user/` | Руководство пользователя | — | — | — | — | · |
| `docs/dev/runbooks/` | Что делать при происшествии | · | · | — | — | · |
| `LICENSES/` | Тексты лицензий | · | · | · | · | · |
| `.cargo/` | Проверка зависимостей Rust | — | — | — | — | · |
| `.config/` | Версии инструментов и тестов | — | — | — | — | · |
| `.devcontainer/` | Среда разработки в контейнере | — | — | — | — | · |
| `.claude/` | Правила для агентов | · | · | · | · | · |
| `Cargo.*` | Состав и версии зависимостей Rust | — | — | — | — | · |
| `README*.md` | Первая страница проекта | · | · | · | · | · |
| `LICENSE` | Лицензия | · | · | · | · | · |
| `AGENTS.md` | Правила для агентов | · | · | · | · | · |
| `REUSE.toml` | Лицензии файлов | — | — | — | — | · |
| `.env.example` | Образец настроек без секретов | · | · | — | — | · |
| `.gitignore` | Что не попадает в git | · | · | — | — | · |
| `.gitattributes` | Настройки git | — | — | — | — | · |
| `.editorconfig` | Стиль файлов | — | — | — | — | · |
| `.pre-commit-config.yaml` | Проверки перед коммитом | — | — | — | — | · |
| `.justfile` | Команды проекта | — | — | — | — | · |
| `rust-toolchain.toml` | Версия Rust | — | — | — | — | · |
