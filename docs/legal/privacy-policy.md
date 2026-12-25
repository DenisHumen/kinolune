# Политика конфиденциальности / Privacy Policy

> Черновик для LEGAL-007 · версия 4 · 2026-12-25 (у проекта есть сервер Kinolune+, §5 и §10; счётчик установок — §5.1). Вступает в силу с первой публичной сборки.
> «project_alpha» — рабочее название. После DEC-004 его заменят на итоговое имя приложения и NAS-ОС.
> Ответы для анкет App Store и Google Play: [store-privacy.md](store-privacy.md).
> **Это не юридическая консультация.** Перед публикацией в сторах текст стоит показать юристу.
>
> *English version below — [jump to English](#english).*

---

## Русская версия

### 1. Коротко

- **Мы не собираем ваши данные.** В сегодняшних сборках нет связи с серверами проекта и учётных записей, а рекламы и трекинга нет ни в каких. Разработчики project_alpha не получают и не видят ваши медиатеки, историю просмотров, поисковые запросы, IP-адреса и пароли.
- Единственное, что приложение и ваш медиасервер сами сообщают проекту, — **обезличенный счётчик установок** раз в день. Он есть только в сборках, которые знают адрес нашего сервера, о нём предупреждают до первой отправки, и он выключается (§5.1). Сегодня таких сборок нет.
- Всё хранится **на ваших устройствах**: в приложении, на вашем медиасервере или NAS, в ваших сетевых папках.
- Чтобы найти обложки, описания, субтитры и тексты песен, приложение **само обращается к публичным сервисам** (TMDB, AniList и др.). Эти сервисы видят ваш IP-адрес и сам запрос. Их список — в §4.
- Отчёты о сбоях сохраняются **только если вы это включили**. Отправить отчёт можете **только вы, вручную**.

### 2. К чему относится политика

К приложениям project_alpha на всех платформах: iOS, iPadOS, tvOS, macOS, Android, Android TV, Windows, Linux, а также к медиасерверу project_alpha и NAS-ОС на его основе. Все они — свободное ПО под лицензией MPL-2.0. Исходный код открыт: <https://github.com/DenisHumen/kinolune>, и любое утверждение этой политики можно проверить по коду.

Политика не относится к сторонним сервисам, к которым обращается приложение (§4), к магазинам приложений (Apple, Google, Microsoft) и к сайтам площадок пожертвований. У каждого из них своя политика.

### 3. Что хранится на ваших устройствах

| Данные | Где хранится | Зачем |
|---|---|---|
| Медиатека: пути к файлам, названия, распознанные ID (TMDB, AniDB и др.), обложки, кэш метаданных | Локальная база SQLite и кэш приложения или вашего сервера | Показ медиатеки |
| Прогресс и история просмотра и прослушивания, избранное, профили | Там же | «Продолжить», синхронизация между вашими устройствами |
| Настройки | Там же | Работа приложения |
| Адреса ваших источников (SMB, NFS, WebDAV, Plex, Jellyfin, Emby, ваш сервер) | Там же | Подключение к источникам |
| **Пароли, токены и API-ключи** (сетевые папки, Plex/Jellyfin/Emby, Twitch, Trakt, OpenSubtitles, AniDB, ваши ключи TMDB, TVDB, LLM и др.) | **Системное защищённое хранилище:** Keychain (iOS, iPadOS, tvOS, macOS), Android Keystore, Windows Credential Manager/DPAPI, Secret Service (Linux). Если на Linux его нет — зашифрованный файл, и приложение предупредит об этом | Вход в ваши сервисы. В логи и отчёты секреты не попадают: они маскируются |
| Чат Twitch: ваша переписка (ваши сообщения, ответы и упоминания вас) — без срока; остальные увиденные сообщения — не дольше суток | Локальная база и отдельные файлы на этом устройстве. Переписка попадает на другие ваши устройства, в вашу папку синхронизации или в облако Kinolune+, только если вы это включили, и только зашифрованной общим ключом устройств вашей семьи: мы её прочитать не можем | Поиск по переписке; сохранение выключается, а удалить можно одно сообщение, переписку с человеком или всю историю |
| Копия для Apple Watch: последний главный экран (названия, прогресс до шести недосмотренных) и показанные картинки, до 20 МБ и не дольше 30 дней | Кэш приложения на ваших часах. **Не хранится**, если включён App Lock или у профиля свой PIN; стирается, когда часы узнают от iPhone о блокировке или смене профиля | Показ медиатеки на часах. Данные идут с iPhone на часы средствами Apple и не попадают к нам |
| Что играет сейчас, для циферблата Apple Watch: название, устройство, место в фильме | Один файл на ваших часах, всегда только последнее состояние. **Без названия**, если включён App Lock или у профиля свой PIN | Виджет «Пульт». К нам не попадает |
| Логи | Папка приложения, с ротацией | Диагностика; пути и токены из логов вырезаются |
| Отчёты о сбоях | Папка приложения, **только при включённой настройке** | Диагностика (§6) |

Удалить всё можно, удалив приложение или его данные в настройках системы, а на сервере — удалив папку данных сервера.

### 4. Что приложение отправляет напрямую сторонним сервисам

Запросы идут **с вашего устройства или с вашего сервера прямо в сервис**, минуя серверы проекта. Каждый сервис видит ваш **IP-адрес**, **User-Agent** (имя и версия приложения) и **содержимое запроса**. Как сервис обрабатывает эти данные, определяет его собственная политика конфиденциальности. Большинство интеграций можно выключить в настройках, а некоторые работают только после того, как вы их включите.

| Сервис | Когда | Что передаётся (кроме IP и User-Agent) |
|---|---|---|
| **TMDB** (The Movie Database) | Распознавание фильмов и сериалов, карточки, поиск | Название и год, разобранные из имени файла или папки, ID TMDB, текст вашего поиска, язык; ключ API проекта или ваш |
| **AniList** | Распознавание аниме | Название, ID |
| **YouTube** (`youtube-nocookie.com`), **Vimeo** | Трейлер на странице фильма или сериала, если своего файла трейлера нет; **только когда вы открыли страницу**, выключается в «Настройки → Трейлеры» | ID ролика из TMDB, язык интерфейса. Ролик играет официальный встроенный плеер сервиса; приложение его не скачивает |
| **Shikimori** | Распознавание аниме, русские названия | Название, ID |
| **Kitsu** (kitsu.app) | Распознавание аниме, которое AniList не нашёл уверенно по названию, записанному кириллицей (META-041); без ключа | Название (латиницей, транслитерация названия из имени файла или папки) |
| **AniDB** | Аниме, если вы ввели свой аккаунт AniDB | ed2k-хэш файла и размер, ID; ваш логин AniDB |
| **TVmaze** (tvmaze.com) | Эпизоды ежедневных шоу по дате эфира, если в имени файла дата вместо номера (META-012), и сериалы, которых нет в TMDB (META-043); без ключа | Название шоу или его ID TheTVDB/IMDb и дата эфира |
| **Wikidata, Википедия, Викисклад** (wikidata.org, wikipedia.org, commons.wikimedia.org) | Фильмы и сериалы, которых нет в TMDB или у которых там нет описания, постера, года или длительности (META-043); без ключа | Название или ID IMDb/TMDB, язык описания; адрес страницы или картинки, которую показывает карточка |
| **TheTVDB** (thetvdb.com) | **Только если вы ввели свой ключ** в «Настройки → Метаданные»: эпизоды ежедневных шоу, которых нет в TMDB и TVmaze (META-012) | Название шоу или его ID и дата эфира; ваш ключ и PIN (только при входе) |
| **Fanart.tv** (fanart.tv) | Прозрачные логотипы и арты распознанных фильмов и сериалов (META-012) | ID TMDB фильма или ID TheTVDB сериала; ключ проекта и ваш личный ключ, если указан |
| **OpenSubtitles** | Поиск и загрузка субтитров; распознавание фильма или сериала, который TMDB не нашёл по названию (META-012) | Хэш файла (moviehash) и размер, ID фильма или серии, язык; ваш логин OpenSubtitles, если указан. Для распознавания — только хэш (16 символов), без имени и пути файла |
| **Сервис Kinolune+** (наш сервер, SUB-014) | **Только с подпиской и только если вы включили** «Настройки → Метаданные → Метаданные через Kinolune+»: те же поиск и карточки TMDB, логотипы Fanart.tv и субтитры OpenSubtitles без своих ключей | То же, что этим сервисам напрямую (название и год, ID, хэш файла, языки), и служебный токен аккаунта. Мы считаем запросы на аккаунт, но не записываем, кто что искал; ответы лежат в общем кэше без связи с аккаунтом. Сервисам не передаётся ни ваш адрес, ни аккаунт. Картинки и файл субтитров приложение скачивает у сервиса само |
| **SubDL** (второй источник субтитров, PLAY-016) | Поиск и загрузка субтитров по нажатию «Найти субтитры» | ID фильма или сериала (IMDb/TMDB), сезон и серия, языки; без ID — название и год. Хэш файла, имя и путь не передаются. Ключ API — приложения (или ваш, если вы его указали) |
| **MusicBrainz**, **Cover Art Archive** | Метаданные музыки и обложки | Исполнитель, альбом, трек, ID MusicBrainz из тегов |
| **AcoustID** | **Только если вы включили** распознавание музыки по звуку | Акустический отпечаток трека и длительность |
| **trace.moe** | **Включено по умолчанию** (с 2026-12-10, META-042), только для аниме, которое не узнано по названию (в том числе для сериала или фильма, который похож на аниме: аниме-озвучка в имени, японская дорожка, аниме в соседних папках) | До 10 кадров одной серии (JPEG 640 пикселей в ширину, по одному запросу на кадр); имя файла и другие данные не передаются. По условиям trace.moe кадры не хранятся и удаляются сразу после поиска. **Перед первой отправкой** приложение один раз показывает уведомление о том, что кадры уходят на trace.moe, и кадры уходят только после «Понятно»; кнопка «Выключить» в нём и переключатель «Настройки → Медиатека и источники → Метаданные → Распознавать аниме по кадрам» останавливают любую отправку кадров |
| **Open Library** (openlibrary.org) | Описание и сведения об аудиокниге (MUS-019) | Название и автор книги из тегов или имени папки; больше ничего, без ключа |
| **LRCLIB** | Синхронизированные тексты песен | Исполнитель, трек, альбом, длительность |
| **Twitch** (API Helix, видео, чат) и сервисы эмодзи **7TV**, **BTTV**, **FFZ** | Раздел Twitch | Ваш токен Twitch после входа по коду устройства (пароль Twitch приложение не видит), ID каналов и VOD, сообщения чата, которые вы отправляете |
| **Trakt** | **Только если вы подключили** свой аккаунт Trakt | История и прогресс просмотра, оценки, список «посмотреть позже» — в ваш аккаунт Trakt |
| **Plex**, **Jellyfin**, **Emby** | Если вы добавили такой сервер | Запросы к **вашему** серверу; для Plex — также вход через plex.tv |
| **Релеи iroh** (встроенный в ваш сервер или ваш собственный; ретранслятор Kinolune+ — только с подпиской) | Удалённый доступ к **вашему** серверу, если вы его включили | Соединение зашифровано от устройства до сервера; релей видит только IP-адреса и зашифрованный трафик, но не содержимое. У ретранслятора Kinolune+ есть месячный предел трафика, поэтому мы храним, сколько байт за месяц прошло за счёт аккаунта: без времени, содержимого и собеседников, около трёх месяцев; удаляется вместе с аккаунтом |
| **GitHub** (github.com, raw.githubusercontent.com, GitHub Pages, ghcr.io) | Обновление таблиц маппинга аниме и подписанного конфига приложения; проверка обновлений в сборках вне сторов; загрузка обновлений NAS-ОС | Обычный HTTP-запрос файла (IP, User-Agent) |
| **GitHub** (api.github.com, github.com, raw.githubusercontent.com): базы аниме | Раз в сутки, если не выключено в «Настройки → Метаданные → Обновлять базу аниме» (включено по умолчанию): проверка последнего выпуска anime-offline-database (cedya77, ODbL) и, если он новее, загрузка (~6 МБ) с проверкой; так же обновляется список сопоставлений эпизодов Anime-Lists | Прямой запрос с вашего устройства без учётной записи, токена и идентификаторов устройства; GitHub видит ваш IP-адрес и User-Agent приложения |
| **Mozilla** (firefox-settings-attachments.cdn.mozilla.net): модели перевода названий | Включено по умолчанию, выключается в «Настройки → Метаданные → Перевод названий для поиска». Один раз на язык (русский, украинский), когда в медиатеке впервые встретилось название, которого нет в базах; загрузка до 13 МБ, в приложении — не через мобильную сеть | Обычный HTTP-запрос файла (IP, User-Agent). Сам перевод идёт на устройстве, название Mozilla не получает |
| **Хостинг загрузок** (например, Cloudflare R2) | Скачивание ISO и обновлений NAS-ОС | Обычный HTTP-запрос файла |
| **Провайдер LLM** (только ваш ключ API) | **Только если вы включили** помощь LLM в распознавании с собственным ключом | Имена файлов и папок, которые нужно распознать. По умолчанию используется локальная модель или функция выключена |

**Проверка обновлений** (только сборки с GitHub, не из магазинов): раз в сутки и по кнопке «Проверить обновления» приложение напрямую с устройства читает подписанный список выпусков своего канала на сайте проекта (GitHub Pages, `…github.io/kinolune/updates/`), а описание найденного выпуска — у `api.github.com` (пока на сайте нет списка канала — и сам список выпусков). Запросы содержат только User-Agent `Kinolune` — без аккаунта, токена, cookie, версии приложения и идентификаторов устройства; файл обновления скачивается с GitHub так же. Ежедневную проверку можно выключить: «Настройки → О программе → Обновления → Проверять обновления раз в день».

Синхронизация между **вашими** устройствами идёт напрямую по локальной сети (обнаружение через mDNS), через вашу сетевую папку (служебные файлы `.project_alpha/state/`) или через ваш собственный сервер. Проект при этом ничего не получает.

### 5. Чего мы не делаем

- Не встраиваем SDK аналитики, рекламы, атрибуции и трекинга.
- Не используем рекламные идентификаторы (IDFA, рекламный ID Android) и не отслеживаем вас в других приложениях и на сайтах.
- Не продаём и не передаём ваши данные.
- Не требуем учётную запись: всё, что работает на ваших устройствах и вашем сервере, работает без неё.

**Kinolune+.** У проекта есть свой сервер для будущей подписки Kinolune+. Сегодняшние сборки к нему не обращаются, войти в аккаунт в них нельзя. Когда подписка появится, на сервере будут данные тех, кто сам вошёл в аккаунт. До этого в политике появится раздел о том, что именно хранится, зачем, сколько и как это удалить.

### 5.1. Счётчик установок

Чтобы знать, сколько людей пользуется Kinolune и на каких платформах, приложение и медиасервер раз в день (по UTC) отправляют проекту по одной отметке:

| Что | Пример | Зачем |
|---|---|---|
| Случайный идентификатор **на один день** | 32 случайных символа; завтра — другие | Не посчитать одну установку дважды за день. Связать два дня или узнать человека по нему нельзя |
| Тип | «приложение» или «сервер» | Отличить приложение от медиасервера |
| Платформа | `windows`, `android_tv`; у сервера `linux`, `windows`, `macos` или `docker` | Какие платформы развивать |
| Версия приложения или сервера | `1.2.0` | Какие версии ещё в ходу |
| «Первая отметка» | да — один раз за установку | Число новых установок |

Больше в отметке ничего нет: ни имени устройства, ни аккаунта, ни сведений о медиатеке, источниках и просмотрах. Как при любом запросе, сервер видит IP-адрес, но в статистику он не записывается. Хэш дневного идентификатора удаляется через два дня, остаются только суммы по дням, платформам и версиям.

- Счётчик включён по умолчанию, но **до первой отправки** приложение показывает на Главной карточку «Счётчик установок» с кнопками «Понятно» и «Выключить». Если на карточку не ответить, отметки начнутся со следующего запуска.
- Выключить его можно в любой момент: «Настройки → Конфиденциальность → Учитывать эту установку». После этого ничего не отправляется.
- **Медиасервер** ничего не отправляет, пока его администратор не ответит на веб-странице сервера, в мастере настройки или на главной: там написано, что уходит, и стоит галочка «Учитывать этот сервер» (по умолчанию включена). Если сервер настроен только через приложение и веб-страницу никто не открывал, отметок нет.
- Выключить счётчик сервера можно той же галочкой, переменной `ALPHA_MEDIA_INSTALL_COUNT=off` или строкой `install_count = false` в разделе `[stats]` файла настроек.
- В сборках без адреса нашего сервера счётчика нет вовсе, как и этих пунктов в приложении и на странице сервера.

### 6. Отчёты о сбоях и диагностика

- По умолчанию отчёты о сбоях **не сохраняются**. Если вы включите их в настройках, приложение сохранит отчёт **локально**.
- Из отчёта и логов автоматически удаляются пути к вашим файлам, токены и пароли.
- Отчёты и логи приложение **само не отправляет**. Чтобы помочь с ошибкой, вы можете экспортировать отчёт и **сами** приложить его к issue на GitHub. Перед отправкой его можно просмотреть. Опубликованный issue виден всем, и на него распространяется политика GitHub.
- Магазины и ОС могут собирать собственную диагностику по вашим системным настройкам (например, «Делиться с разработчиками приложений» на устройствах Apple или отчёты о сбоях Android). Это регулируется политикой Apple или Google и включается и выключается в настройках системы.

### 7. Пожертвования

Проект живёт на добровольные пожертвования. В сборках вне сторов есть ссылки на площадки (GitHub Sponsors, Open Collective, Liberapay, Ko-fi). Платёж обрабатывает площадка по своей политике; проект видит только то, что площадка показывает получателю. Если в сборке для стора будут «чаевые» через встроенные покупки, платёж целиком обрабатывают Apple или Google. Приложение не получает ваших платёжных данных.

### 8. Дети

Приложение не предназначено специально для детей, и в сегодняшних сборках ни у кого не собирает персональные данные, в том числе у детей до 13 лет (до 16 — в ЕС). Детские профили и родительский контроль работают локально.

### 9. Безопасность

Секреты хранятся в системном защищённом хранилище (§3). Запросы к внешним сервисам идут по HTTPS там, где сервис его поддерживает. Удалённый доступ к серверу по умолчанию выключен и использует шифрование. Об уязвимостях сообщайте по [SECURITY.md](../../.github/SECURITY.md).

### 10. Ваши права

В сегодняшних сборках мы не обрабатываем ваши персональные данные, поэтому запросы на доступ, исправление или удаление к проекту обычно неприменимы: все данные у вас, и вы управляете ими сами (§3). Чтобы воспользоваться правами (GDPR и др.) у стороннего сервиса из §4, обратитесь к этому сервису. С появлением аккаунтов Kinolune+ (§5) этот раздел изменится.

### 11. Изменения

Политика меняется только через публичный pull request в репозитории, и история правок видна на GitHub. Если в приложении появится новый внешний сервис, сначала обновится эта политика.

### 12. Контакты

- Вопросы: [GitHub Issues](https://github.com/DenisHumen/kinolune/issues).
- Уязвимости и приватные обращения: [Private Vulnerability Reporting](https://github.com/DenisHumen/kinolune/security/advisories/new).
- Email для обращений по приватности: *будет добавлен владельцем перед публикацией в сторах (Google Play требует контакт).*

---

<a id="english"></a>

## English version

### 1. Summary

- **We do not collect your data.** Today's builds have no connection to project servers and no accounts, and no build has ads or tracking. The project_alpha developers never receive or see your libraries, watch history, searches, IP address or passwords.
- The only thing the app and your media server themselves tell the project is an **anonymous install count** once a day. It exists only in builds that know our server's address, you are told before the first one is sent, and you can turn it off (§5.1). There are no such builds today.
- Everything stays **on your devices**: in the app, on your own media server or NAS, in your own network shares.
- To fetch artwork, descriptions, subtitles and lyrics, the app **contacts public services directly** (TMDB, AniList, etc.). Those services see your IP address and the request itself; see §4.
- Crash reports are stored **only if you turn them on**, and are sent **only by you, manually**.

### 2. Scope

This policy covers the project_alpha apps on all platforms (iOS, iPadOS, tvOS, macOS, Android, Android TV, Windows, Linux), the project_alpha media server and the NAS OS built on it. All of them are free software under MPL-2.0. The source code is public at <https://github.com/DenisHumen/kinolune>, so every statement here can be verified against the code.

It does not cover the third-party services the app contacts (§4), app stores (Apple, Google, Microsoft) or donation platforms. Each has its own policy.

### 3. Data stored on your devices

| Data | Where | Why |
|---|---|---|
| Library: file paths, titles, matched IDs (TMDB, AniDB, …), artwork, metadata cache | Local SQLite database and cache of the app or your server | Showing your library |
| Watch/listen progress and history, favourites, profiles | Same | "Continue", sync between your own devices |
| Settings | Same | App operation |
| Your sources (SMB, NFS, WebDAV, Plex, Jellyfin, Emby, your server) | Same | Connecting to them |
| **Passwords, tokens and API keys** (shares, Plex/Jellyfin/Emby, Twitch, Trakt, OpenSubtitles, AniDB, your own TMDB/TVDB/LLM keys, …) | **OS secure storage:** Keychain (iOS, iPadOS, tvOS, macOS), Android Keystore, Windows Credential Manager/DPAPI, Secret Service (Linux). If unavailable on Linux, an encrypted file is used and the app warns you | Signing in to your services. Secrets are masked in logs and reports |
| Twitch chat: your conversations (your messages, replies and mentions of you), with no time limit; other messages you saw, for a day at most | Local database and separate files on this device. Conversations reach your other devices, your sync folder or the Kinolune+ cloud only if you turn that on, and only encrypted with the key your family's devices share: we cannot read them | Searching your conversations; saving can be turned off, and you can delete one message, a conversation with a person or the whole history |
| Copy for Apple Watch: the last home screen (titles, progress of up to six unfinished ones) and the pictures shown, up to 20 MB and no longer than 30 days | Cache of the app on your watch. **Not kept** when App Lock is on or the profile has its own PIN; erased once the watch hears from the iPhone about a lock or another profile | Showing your library on the watch. The data goes from the iPhone to the watch by Apple's means and never reaches us |
| What plays now, for the Apple Watch face: title, device, position | One file on your watch, only the latest state. **Without the title** when App Lock is on or the profile has its own PIN | The «Remote» widget. Never reaches us |
| Logs | App folder, rotated | Diagnostics; paths and tokens are stripped |
| Crash reports | App folder, **only if enabled** | Diagnostics (§6) |

You can delete everything by uninstalling the app or clearing its data in system settings, and on the server by deleting its data folder.

### 4. What the app sends directly to third-party services

Requests go **from your device or your own server straight to the service**, never through project servers. Each service sees your **IP address**, the **User-Agent** (app name and version) and the **request content**, and handles them under its own privacy policy. Most integrations can be turned off in settings; some work only after you turn them on.

| Service | When | What is sent (besides IP and User-Agent) |
|---|---|---|
| **TMDB** (The Movie Database) | Movie/TV matching, details, search | Title and year parsed from the file or folder name, TMDB IDs, your search text, language; project or your own API key |
| **AniList** | Anime matching | Title, IDs |
| **YouTube** (`youtube-nocookie.com`), **Vimeo** | The trailer of a movie or show page when there is no trailer file of your own; **only once you open the page**; can be turned off in Settings → Trailers | The video ID from TMDB, the UI language. The service's official embedded player plays it; the app never downloads it |
| **Shikimori** | Anime matching, Russian titles | Title, IDs |
| **Kitsu** (kitsu.app) | Anime that AniList did not match confidently by a title written in Cyrillic (META-041); no key | Title (in Latin script, a transliteration of the file or folder name) |
| **AniDB** | Anime, if you add your AniDB account | ed2k file hash and size, IDs; your AniDB login |
| **TVmaze** (tvmaze.com) | Episodes of daily shows by air date, when a file name has a date instead of a number (META-012), and series TMDB does not have (META-043); no key | Show title or its TheTVDB/IMDb ID and the air date |
| **Wikidata, Wikipedia, Wikimedia Commons** (wikidata.org, wikipedia.org, commons.wikimedia.org) | Films and series that TMDB does not have, or has without a description, poster, year or running time (META-043); no key | The title or an IMDb/TMDB ID and the language of the description; the address of the page or picture the card shows |
| **TheTVDB** (thetvdb.com) | **Only if you entered your own key** in «Settings → Metadata»: daily-show episodes that TMDB and TVmaze do not have (META-012) | Show title or its ID and the air date; your key and PIN (at sign-in only) |
| **Fanart.tv** (fanart.tv) | Clear logos and clear art of recognized movies and shows (META-012) | TMDB movie ID or TheTVDB show ID; the project key and your personal key, if set |
| **OpenSubtitles** | Subtitle search and download; recognizing a movie or show that TMDB did not find by its name (META-012) | File hash (moviehash) and size, movie/episode IDs, language; your OpenSubtitles login if set. For recognition only the hash (16 characters), never the file name or path |
| **Kinolune+ service** (our server, SUB-014) | **Only with a subscription and only if you turned on** Settings → Metadata → Metadata through Kinolune+: the same TMDB search and details, Fanart.tv logos and OpenSubtitles subtitles without your own keys | The same as sent to those services directly (title and year, IDs, file hash, languages) and a service token of your account. We count requests per account but do not record who looked for what; answers are kept in a shared cache not linked to accounts. The services get neither your address nor your account. Pictures and the subtitle file are downloaded by the app from the service itself |
| **SubDL** (second subtitle source, PLAY-016) | Subtitle search and download when you press "Find subtitles" | Movie or show IDs (IMDb/TMDB), season and episode, languages; without IDs the title and year. No file hash, name or path. The API key is the app's (or yours, if you set one) |
| **MusicBrainz**, **Cover Art Archive** | Music metadata and covers | Artist, album, track, MusicBrainz IDs from tags |
| **AcoustID** | **Only if you enable** audio fingerprinting | Audio fingerprint and duration |
| **trace.moe** | **On by default** (since 2026-12-10, META-042), only for anime not recognised by its name (including a show or a film that looks like anime: an anime dubbing team in the name, a Japanese audio track, anime in the folders next to it) | Up to 10 frames of one episode (JPEG, 640 pixels wide, one request per frame); no file name or other data. Under trace.moe's terms the frames are not kept and are deleted right after the search. **Before the first upload** the app shows a one-time notice that frames go to trace.moe, and frames are sent only after «Got it»; its «Turn off» button and the switch Settings → Library & sources → Metadata → «Recognise anime by its frames» stop every frame upload |
| **Open Library** (openlibrary.org) | Audiobook description and details (MUS-019) | Book title and author from tags or the folder name; nothing else, no key |
| **LRCLIB** | Synced lyrics | Artist, track, album, duration |
| **Twitch** (Helix API, video, chat) and emote services **7TV**, **BTTV**, **FFZ** | Twitch section | Your Twitch token after device-code sign-in (the app never sees your Twitch password), channel and VOD IDs, chat messages you send |
| **Trakt** | **Only if you connect** your Trakt account | Watch history and progress, ratings, watchlist — to your Trakt account |
| **Plex**, **Jellyfin**, **Emby** | If you add such a server | Requests to **your** server; for Plex also sign-in via plex.tv |
| **iroh relays** (the one built into your server or your own; the Kinolune+ relay only with a subscription) | Remote access to **your** server, if enabled | Connections are end-to-end encrypted between device and server; a relay sees only IP addresses and encrypted traffic, never content. Traffic through the Kinolune+ relay has a monthly limit, so we keep how many bytes passed on behalf of the account each month: no times, content or who talked to whom, for about three months; deleted with the account |
| **GitHub** (github.com, raw.githubusercontent.com, GitHub Pages, ghcr.io) | Updating anime mapping tables and the signed app config; update checks in non-store builds; NAS OS updates | Plain HTTP file request (IP, User-Agent) |
| **GitHub** (api.github.com, github.com, raw.githubusercontent.com): anime databases | Once a day, unless turned off in Settings → Metadata → "Update the anime database" (on by default): the latest release of anime-offline-database (cedya77, ODbL) is checked and, if newer, downloaded (~6 MB) and verified; the Anime-Lists episode mapping list is refreshed the same way | A direct request from your device with no account, token or device identifier; GitHub sees your IP address and the app's User-Agent |
| **Mozilla** (firefox-settings-attachments.cdn.mozilla.net): title translation models | On by default, can be turned off in Settings → Metadata → "Translate titles for search". Once per language (Russian, Ukrainian), when the library first has a title no database knows; up to 13 MB, in the app not over mobile data | Plain HTTP file request (IP, User-Agent). The translation itself runs on the device; Mozilla does not receive the title |
| **Download hosting** (e.g. Cloudflare R2) | Downloading the NAS OS ISO and updates | Plain HTTP file request |
| **LLM provider** (your own API key only) | **Only if you enable** LLM-assisted matching with your own key | File and folder names to be matched. By default a local model is used or the feature is off |

**Update checks** (GitHub builds only, not store builds): once a day and when you press "Check for updates" the app reads the signed release list of its channel from the project site (GitHub Pages, `…github.io/kinolune/updates/`) and the notes of a found release from `api.github.com` (and, while the site has no list for the channel yet, the list itself), straight from your device. The requests carry only the User-Agent `Kinolune` — no account, token, cookie, app version or device identifier; an update file is downloaded from GitHub the same way. You can turn the daily check off: Settings → About → Updates → "Check for updates once a day".

Sync between **your own** devices goes directly over your local network (mDNS discovery), through your network share (`.project_alpha/state/` files) or through your own server. The project receives nothing.

### 5. What we do not do

- No analytics, advertising, attribution or tracking SDKs.
- No advertising identifiers (IDFA, Android Advertising ID); no tracking across other apps or websites.
- No selling or sharing of your data.
- No account is required: everything that runs on your devices and your own server works without one.

**Kinolune+.** The project has its own server for the future Kinolune+ subscription. Today's builds do not contact it, and you cannot sign in to an account in them. Once the subscription is available, the server will hold data of people who chose to sign in. Before that, this policy will get a section on what is stored, why, for how long and how to delete it.

### 5.1. Install count

To know how many people use Kinolune and on which platforms, the app and the media server each send the project one mark a day (UTC):

| What | Example | Why |
|---|---|---|
| A random identifier **for one day** | 32 random characters; different ones tomorrow | Not to count one install twice a day. It cannot link two days or identify a person |
| Kind | "app" or "server" | To tell the app from the media server |
| Platform | `windows`, `android_tv`; for the server `linux`, `windows`, `macos` or `docker` | Which platforms to work on |
| Version of the app or the server | `1.2.0` | Which versions are still in use |
| "First mark" | yes, once per install | The number of new installs |

There is nothing else in it: no device name, no account, nothing about your library, sources or viewing. As with any request, the server sees an IP address, but it is not written to the statistics. The hash of the daily identifier is deleted after two days; only totals by day, platform and version remain.

- The count is on by default, but **before the first mark is sent** the app shows a "Counting installs" card on Home with "Got it" and "Turn off". If you leave it unanswered, marks start with the next launch.
- You can turn it off at any time: Settings → Privacy → "Count this install". Nothing is sent after that.
- The **media server** sends nothing until its administrator answers on the server's web page, in the setup or on the home page: it says what is sent and has a "Count this server" box (on by default). If the server was set up only through the app and nobody opened its web page, no marks are sent.
- You can turn the server's count off with the same box, with `ALPHA_MEDIA_INSTALL_COUNT=off`, or with `install_count = false` in the `[stats]` section of its configuration file.
- Builds without our server's address have no counter at all, and no such setting in the app or on the server's page.

### 6. Crash reports and diagnostics

- Crash reports are **off by default**. If you enable them, they are stored **locally**.
- File paths, tokens and passwords are automatically removed from reports and logs.
- The app **never sends reports or logs by itself**. To report a problem, you can export a report, review it and attach it **yourself** to a GitHub issue. Published issues are public and fall under GitHub's privacy policy.
- App stores and operating systems may collect their own diagnostics according to your system settings (for example Apple's "Share with App Developers" or Android crash reporting). That is governed by Apple's or Google's policies and controlled in system settings.

### 7. Donations

The project is funded by voluntary donations. Non-store builds link to donation platforms (GitHub Sponsors, Open Collective, Liberapay, Ko-fi). The platform processes the payment under its own policy; the project sees only what the platform shows to recipients. If a store build offers optional tips via in-app purchase, the payment is processed entirely by Apple or Google; the app never receives your payment details.

### 8. Children

The app is not directed specifically at children, and today's builds collect no personal data from anyone, including children under 13 (under 16 in the EU). Kids profiles and parental controls work locally.

### 9. Security

Secrets are kept in OS secure storage (§3). Requests to external services use HTTPS where the service supports it. Remote access to your server is off by default and encrypted. Report vulnerabilities as described in [SECURITY.md](../../.github/SECURITY.md).

### 10. Your rights

In today's builds we do not process your personal data, so access, correction or deletion requests to the project generally do not apply: all data is with you, and you control it (§3). To exercise your rights (GDPR, etc.) with a third-party service from §4, contact that service. This section will change once Kinolune+ accounts (§5) are available.

### 11. Changes

This policy changes only through a public pull request in the repository, and its history is visible on GitHub. Any new external service is added to this policy before it ships in the app.

### 12. Contact

- Questions: [GitHub Issues](https://github.com/DenisHumen/kinolune/issues).
- Vulnerabilities and private reports: [Private Vulnerability Reporting](https://github.com/DenisHumen/kinolune/security/advisories/new).
- Privacy contact email: *to be added by the owner before store submission (Google Play requires a contact).*
