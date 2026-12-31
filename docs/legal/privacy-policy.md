# Политика конфиденциальности / Privacy Policy

> Версия 9 · 2027-01-01, **черновик: действует только для сборок с ключом аккаунта (SUB-051)**: с Kinolune+ ключ облачной синхронизации хранится у нас, и мы технически можем открыть её данные — §3, §5.2. Версия 8 · 2026-12-26: устройства одного аккаунта находят друг друга, облачная синхронизация с Kinolune+ включается сама — §5.2. Версия 7: фото аккаунта и что для него мы просим у Google — §5.2. Версия 6: облачные хранилища, Last.fm и ListenBrainz — §4, как часто проверяются обновления — §4, отпечаток адреса у счётчика — §5.1, запись об устройстве — §5.2, дети — §8. Версия 5 (LEGAL-007) добавила аккаунт Kinolune (§5.2) и счётчик установок (§5.1). Действует для сборок, в которых есть вход в аккаунт (с 0.1.0-alpha.31).
> Ответы для анкет App Store и Google Play: [store-privacy.md](store-privacy.md).
> **Это не юридическая консультация. Юрист этот текст не читал.** Перед публикацией в сторах его стоит показать юристу. / A lawyer has not read this text.
>
> *English version below — [jump to English](#english). Українською про акаунт і лічильник — [нижче](#ukrainian).*

---

## Русская версия

### 1. Коротко

- **Без Kinolune+ мы не знаем, что вы смотрите.** Медиатека, история просмотров, поисковые запросы и пароли остаются у вас. Рекламы и трекинга нет.
- **С облачной синхронизацией Kinolune+ технически можем узнать.** Она хранит у нас зашифрованные профили, историю и источники вместе с паролями сетевых папок, а ключ к ним по умолчанию тоже у нас: так новое устройство получает всё сразу после входа. Мы эти данные не просматриваем. Ключ можно выключить (§5.2).
- **Аккаунт необязателен.** Всё на ваших устройствах и вашем сервере работает без него. Если вы вошли, наш сервер хранит вашу почту, фото аккаунта, если оно есть, номер аккаунта, даты входа и список устройств — всё перечислено в §5.2. Удалить всё это можно в приложении.
- Без входа приложение и ваш медиасервер сообщают проекту только одно — **обезличенный счётчик установок** раз в день. О нём предупреждают до первой отправки, и он выключается (§5.1).
- Всё хранится **на ваших устройствах**: в приложении, на вашем медиасервере или NAS, в ваших сетевых папках.
- Чтобы найти обложки, описания, субтитры и тексты песен, приложение **само обращается к публичным сервисам** (TMDB, AniList и др.). Эти сервисы видят ваш IP-адрес и сам запрос. Их список — в §4.
- Отчёты о сбоях сохраняются **только если вы это включили**. Отправить отчёт можете **только вы, вручную**.

### 2. К чему относится политика

К приложениям Kinolune на всех платформах: iOS, iPadOS, tvOS, macOS, Android, Android TV, Windows, Linux, а также к медиасерверу Kinolune и NAS-ОС на его основе. Все они — свободное ПО под лицензией MPL-2.0. Исходный код открыт: <https://github.com/DenisHumen/kinolune>, и любое утверждение этой политики можно проверить по коду.

Политика не относится к сторонним сервисам, к которым обращается приложение (§4), к магазинам приложений (Apple, Google, Microsoft) и к сайтам площадок пожертвований. У каждого из них своя политика.

### 3. Что хранится на ваших устройствах

| Данные | Где хранится | Зачем |
|---|---|---|
| Медиатека: пути к файлам, названия, распознанные ID (TMDB, AniDB и др.), обложки, кэш метаданных | Локальная база SQLite и кэш приложения или вашего сервера | Показ медиатеки |
| Прогресс и история просмотра и прослушивания, избранное, профили | Там же | «Продолжить», синхронизация между вашими устройствами |
| Для ряда «Для вас сейчас»: какие фильмы и серии медиатеки и когда вы включали на этом устройстве, отметки «Не интересно»; не дольше 400 дней | Отдельный файл в папке приложения. **Не попадает** в синхронизацию, облако, отчёты о сбоях и системные резервные копии | Подборки на Главной. Выключается и очищается в «Настройки → Профиль → Персональные подборки» |
| Настройки | Там же | Работа приложения |
| Адреса ваших источников (SMB, NFS, WebDAV, Plex, Jellyfin, Emby, ваш сервер) | Там же | Подключение к источникам |
| **Пароли, токены и API-ключи** (сетевые папки, Plex/Jellyfin/Emby, Twitch, Trakt, OpenSubtitles, AniDB, ваши ключи TMDB, TVDB, LLM и др.) | **Системное защищённое хранилище:** Keychain (iOS, iPadOS, tvOS, macOS), Android Keystore, Windows Credential Manager/DPAPI, Secret Service (Linux). Если на Linux его нет — зашифрованный файл, и приложение предупредит об этом | Вход в ваши сервисы. В логи и отчёты секреты не попадают: они маскируются |
| Чат Twitch: ваша переписка (ваши сообщения, ответы и упоминания вас) — без срока; остальные увиденные сообщения — не дольше суток | Локальная база и отдельные файлы на этом устройстве. Переписка попадает на другие ваши устройства, в вашу папку синхронизации или в облако Kinolune+, только если вы это включили, и только зашифрованной общим ключом устройств вашей семьи. Если этот ключ хранится у нас (§5.2), технически мы можем её открыть; если нет — не можем | Поиск по переписке; сохранение выключается, а удалить можно одно сообщение, переписку с человеком или всю историю |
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
| **Last.fm** (ws.audioscrobbler.com), **ListenBrainz** (api.listenbrainz.org) | **Только если вы подключили** свой аккаунт там | Что играет сейчас и что вы прослушали: исполнитель, трек, альбом, длительность, номер и ID MusicBrainz трека, время — в ваш аккаунт у этого сервиса |
| **Google Диск**, **OneDrive**, **Dropbox**, **MEGA** | **Только если вы добавили** такое хранилище как источник | Вход у самого сервиса и запросы к **вашему** хранилищу: список папок и чтение файлов; приложение в нём ничего не меняет. У Google Диска, OneDrive и Dropbox приложение также узнаёт почту или имя этого аккаунта, чтобы подписать источник; они хранятся вместе с источником на ваших устройствах или вашем сервере. У MEGA вход — по почте и паролю в приложении: пароль не отправляется, уходит вычисленный из него ключ |
| **Plex**, **Jellyfin**, **Emby**, **Nextcloud**, **Subsonic** (и совместимые, например Navidrome) | Если вы добавили такой сервер | Запросы к **вашему** серверу; для Plex — также вход через plex.tv |
| **Релеи iroh** (встроенный в ваш сервер или ваш собственный; ретранслятор Kinolune+ — только с подпиской) | Доступ к **вашему** серверу вне дома. Он включён по умолчанию, выключить его можно в настройках | Без Kinolune+ ни приложение, ни ваш сервер к нашему ретранслятору не обращаются. Когда Kinolune+ кончается, приложение говорит об этом серверу, как только окажется рядом с ним; до этого сервер может держать соединение ещё до 30 дней. С Kinolune+ приложение дважды в день просит у нас допуск для вашего устройства и сервера, а сервер держит соединение с ретранслятором, в том числе когда вы дома; фильмы дома идут напрямую. Соединение зашифровано от устройства до сервера; релей видит IP-адреса, номера узлов и объём зашифрованного трафика, но не содержимое. У ретранслятора Kinolune+ есть месячный предел трафика, поэтому мы храним, сколько байт за месяц прошло за счёт аккаунта: без времени, содержимого и собеседников, около трёх месяцев; удаляется вместе с аккаунтом |
| **GitHub** (github.com, raw.githubusercontent.com, GitHub Pages, ghcr.io) | Обновление таблиц маппинга аниме и подписанного конфига приложения; проверка обновлений в сборках вне сторов; загрузка обновлений NAS-ОС | Обычный HTTP-запрос файла (IP, User-Agent) |
| **GitHub** (api.github.com, github.com, raw.githubusercontent.com): базы аниме | Раз в сутки, если не выключено в «Настройки → Метаданные → Обновлять базу аниме» (включено по умолчанию): проверка последнего выпуска anime-offline-database (cedya77, ODbL) и, если он новее, загрузка (~6 МБ) с проверкой; так же обновляется список сопоставлений эпизодов Anime-Lists | Прямой запрос с вашего устройства без учётной записи, токена и идентификаторов устройства; GitHub видит ваш IP-адрес и User-Agent приложения |
| **Mozilla** (firefox-settings-attachments.cdn.mozilla.net): модели перевода названий | Включено по умолчанию, выключается в «Настройки → Метаданные → Перевод названий для поиска». Один раз на язык (русский, украинский), когда в медиатеке впервые встретилось название, которого нет в базах; загрузка до 13 МБ, в приложении — не через мобильную сеть | Обычный HTTP-запрос файла (IP, User-Agent). Сам перевод идёт на устройстве, название Mozilla не получает |
| **Хостинг загрузок** (например, Cloudflare R2) | Скачивание ISO и обновлений NAS-ОС | Обычный HTTP-запрос файла |
| **Провайдер LLM** (только ваш ключ API) | **Только если вы включили** помощь LLM в распознавании с собственным ключом | Имена файлов и папок, которые нужно распознать. По умолчанию используется локальная модель или функция выключена |

**Проверка обновлений** (только сборки с GitHub, не из магазинов): не чаще раза в шесть часов (если ответа не было — снова через полчаса) и по кнопке «Проверить обновления» приложение напрямую с устройства читает подписанный список выпусков своего канала на сайте проекта (GitHub Pages, `…github.io/kinolune/updates/`), а описание найденного выпуска — у `api.github.com` (пока на сайте нет списка канала — и сам список выпусков). Запросы содержат только User-Agent `Kinolune` — без аккаунта, токена, cookie, версии приложения и идентификаторов устройства; файл обновления скачивается с GitHub так же. Автоматическую проверку можно выключить: «Настройки → О программе → Обновления → Проверять обновления автоматически».

Синхронизация между **вашими** устройствами идёт напрямую по локальной сети (обнаружение через mDNS), через вашу сетевую папку (служебные файлы `.Kinolune/state/`) или через ваш собственный сервер. Проект при этом ничего не получает.

### 5. Чего мы не делаем

- Не встраиваем SDK аналитики, рекламы, атрибуции и трекинга.
- Не используем рекламные идентификаторы (IDFA, рекламный ID Android) и не отслеживаем вас в других приложениях и на сайтах.
- Не продаём и не передаём ваши данные.
- Не требуем учётную запись: всё, что работает на ваших устройствах и вашем сервере, работает без неё.

Сборки, которые вы собрали сами, и сборки F-Droid не знают адреса нашего сервера: в них нет ни счётчика (§5.1), ни аккаунта (§5.2).

### 5.1. Счётчик установок

Чтобы знать, сколько людей пользуется Kinolune и на каких платформах, приложение и медиасервер раз в день (по UTC) отправляют проекту по одной отметке:

| Что | Пример | Зачем |
|---|---|---|
| Случайный идентификатор **на один день** | 32 случайных символа; завтра — другие | Не посчитать одну установку дважды за день. Связать два дня или узнать человека по нему нельзя |
| Тип | «приложение» или «сервер» | Отличить приложение от медиасервера |
| Платформа | `windows`, `android_tv`; у сервера `linux`, `windows`, `macos` или `docker` | Какие платформы развивать |
| Версия приложения или сервера | `1.2.0` | Какие версии ещё в ходу |
| «Первая отметка» | да — один раз за установку | Число новых установок |

Больше в отметке ничего нет: ни имени устройства, ни аккаунта, ни сведений о медиатеке, источниках и просмотрах. Как при любом запросе, сервер видит IP-адрес, но в статистику он не записывается. Для защиты от злоупотреблений отдельно до суток хранится отпечаток адреса, такой же, как в §5.2. Хэш дневного идентификатора удаляется через два дня, остаются только суммы по дням, платформам и версиям.

- Счётчик включён по умолчанию, но **до первой отправки** приложение показывает на Главной карточку «Счётчик установок» с кнопками «Понятно» и «Выключить». Если на карточку не ответить, отметки начнутся со следующего запуска.
- Выключить его можно в любой момент: «Настройки → Профиль → Конфиденциальность → Учитывать эту установку». После этого ничего не отправляется.
- **Медиасервер** ничего не отправляет, пока его администратор не ответит на веб-странице сервера, в мастере настройки или на главной: там написано, что уходит, и стоит галочка «Учитывать этот сервер» (по умолчанию включена). Если сервер настроен только через приложение и веб-страницу никто не открывал, отметок нет.
- Выключить счётчик сервера можно той же галочкой, переменной `ALPHA_MEDIA_INSTALL_COUNT=off` или строкой `install_count = false` в разделе `[stats]` файла настроек.
- В сборках без адреса нашего сервера счётчика нет вовсе, как и этих пунктов в приложении и на странице сервера.

### 5.2. Аккаунт Kinolune

Аккаунт бесплатный и нужен только тем, кому он полезен: на него активируют подарочные коды Kinolune+, и он один на все ваши устройства. Пароля у нас нет: вы входите через Google или Apple в своём браузере, приложение ваш пароль не видит.

Когда вы открываете экран входа, приложение спрашивает сервер, какие способы входа есть. В этом запросе о вас ничего нет.

Что хранит сервер, когда вы вошли:

| Что | Зачем | Сколько |
|---|---|---|
| Номер аккаунта (случайный), дата создания и второй случайный номер — для магазинов | Связать ваш вход и устройства; второй номер называют магазину при покупке Kinolune+, чтобы она попала к вам | Пока есть аккаунт |
| Через кого вы вошли (Google или Apple), ваш номер у них, **почта**, даты первого и последнего входа | Узнать вас при следующем входе, ответить на письмо в поддержку | Пока есть аккаунт |
| Фото аккаунта: маленький квадрат, который сервер рисует заново из фото Google или из выбранного вами файла; откуда оно и когда поставлено | Показывать его вам на ваших устройствах | Пока вы его не смените, не уберёте или не удалите аккаунт; в резервных копиях прежнее фото остаётся ещё до 31 дня. Отметка «фото убрано» хранится, чтобы фото Google не вернулось само |
| Вход: отпечаток ключа сеанса, когда начат и до какого числа | Держать вас в аккаунте | До выхода или 30 дней без использования |
| Устройства: открытый ключ, платформа (например, `windows`), даты | Отличать ваши устройства, чтобы чужое не выдало себя за них | Пока есть аккаунт. Выход из аккаунта эту запись не стирает. Отключить устройство или выйти везде можно в «Настройки → Аккаунт Kinolune → Мои устройства» |
| Kinolune+: до какого числа и откуда (подарок, магазин) | Знать, что вам доступно | Пока есть аккаунт |
| Только с облачной синхронизацией Kinolune+: зашифрованный журнал — профили, история, избранное, сетевые источники с паролями, если вы не оставили источник только на этом устройстве, и остальное, что вы синхронизируете. Локальные папки и личные видео не уходят | Чтобы на всех ваших устройствах было одно и то же | Пока вы не удалите его или аккаунт; в резервных копиях — ещё до 31 дня |
| Только с ней же: ключ аккаунта, запечатанный отдельным секретом, отдельно от журнала | Чтобы устройство, на котором вы вошли, получило всё, даже если остальные выключены | Пока вы его не выключите или не удалите аккаунт; в резервных копиях — ещё до 31 дня |
| Только с Kinolune+ и своим сервером: номера узлов (открытые ключи) вашего устройства и домашних серверов | Чтобы ретранслятор пускал только их | Около недели после последнего запроса приложения, затем стираются |

- Для входа в аккаунт Kinolune мы просим у Google подтверждение входа, адрес почты и основные данные профиля (`openid`, `email`, `profile`). Из профиля берём только фото: при входе сервер скачивает его и хранит уменьшенную копию. Имя Google присылает вместе с ним, мы его не сохраняем. Контакты, Диск и YouTube для этого не запрашиваем и не получаем. Apple фото не передаёт. Сменить или убрать фото можно на странице аккаунта, и следующий вход этого не изменит. Другие пользователи его не видят, в админке Kinolune его нет. Место съёмки и другие скрытые данные файла не сохраняются. Google Диск как источник — отдельный вход, он описан в §4. Почта и номер служат только для входа и поддержки, фото — только чтобы показать его вам: мы эти данные не продаём, не передаём, не используем для рекламы и не обучаем на них ИИ.
- IP-адрес сервер видит, как при любом запросе. Для защиты от перебора он до суток хранит отпечаток адреса, сделанный с секретным ключом. Ключа в базе нет, и по одной базе адрес не восстановить; сам адрес не записывается.
- **Новое устройство.** Дома ваши устройства находят друг друга сами, по домашней сети: в ней видна только метка аккаунта, по которой нельзя узнать ни вас, ни ваш номер, а на наш сервер ничего не уходит. Если новое устройство не дома, а у аккаунта есть Kinolune+, сервер передаёт его запрос другим вашим открытым приложениям и сразу забывает. Запрос зашифрован: мы видим, какие устройства аккаунта связались, когда и сколько данных прошло, но не имена устройств, не рисунки для сверки и не ключ. Впускаете устройство вы, на другом своём устройстве. Если включён ключ аккаунта, этого не нужно: достаточно войти.
- С Kinolune+ **облачная синхронизация включается сама**, когда у вас есть второе устройство. Приложение скажет об этом и покажет выключатель. Если вы её выключили, она сама не включится. Данные шифруются на вашем устройстве.
- **Ключ к ним по умолчанию хранится и у нас.** Поэтому технически мы можем открыть профили, историю, источники и пароли сетевых папок. Мы этого не делаем, не продаём эти данные, не используем для рекламы и не обучаем на них ИИ. Если вы пользовались облаком раньше, приложение сначала спросит, и ключ уйдёт только после «Включить». Тот, кто войдёт в ваш аккаунт Google или Apple, тоже получит вашу библиотеку: защитите его двухэтапным входом.
- **Ключ можно выключить** в настройках аккаунта. Он сразу стирается из рабочей базы, из резервных копий — не позже чем через 31 день, а ваши устройства берут новый. Всё, что записано после этого, мы открыть не можем: видим только размер и время. Новое устройство тогда нужно впустить с другого.
- С Kinolune+ своими устройствами можно управлять и вне дома: сервер знает, какие из них сейчас на связи, передаёт им зашифрованные команды и не хранит их. Адрес для уведомлений есть на сервере, только пока действует Kinolune+; когда она кончается, адрес удаляется в течение часа.
- Заблокированный за нарушения аккаунт хранит причину и срок блокировки; отпечаток входа остаётся до её конца, даже если аккаунт удалить.
- Наша команда ведёт журнал своих действий: кто и когда открывал карточку аккаунта или что-то в нём менял. В выгрузку журнал не входит. При удалении аккаунта его номер из журнала стирается.
- Сервер арендован в Европейском союзе. Резервные копии базы хранятся до 31 дня.

**Выгрузить и удалить.** «Настройки → Аккаунт Kinolune → Выгрузить мои данные» сохраняет всё перечисленное файлом. «Удалить аккаунт» там же стирает это с сервера сразу, а из резервных копий — не позже чем через 31 день. Медиатека, профили и прогресс на ваших устройствах остаются. Доступ Kinolune можно отозвать и у Google: <https://myaccount.google.com/connections>.

### 6. Отчёты о сбоях и диагностика

- По умолчанию отчёты о сбоях **не сохраняются**. Если вы включите их в настройках, приложение сохранит отчёт **локально**.
- Из отчёта и логов автоматически удаляются пути к вашим файлам, токены и пароли.
- Отчёты и логи приложение **само не отправляет**. Чтобы помочь с ошибкой, вы можете экспортировать отчёт и **сами** приложить его к issue на GitHub. Перед отправкой его можно просмотреть. Опубликованный issue виден всем, и на него распространяется политика GitHub.
- Магазины и ОС могут собирать собственную диагностику по вашим системным настройкам (например, «Делиться с разработчиками приложений» на устройствах Apple или отчёты о сбоях Android). Это регулируется политикой Apple или Google и включается и выключается в настройках системы.

### 7. Пожертвования

Проект живёт на добровольные пожертвования. В сборках вне сторов есть ссылки на площадки (GitHub Sponsors, Open Collective, Liberapay, Ko-fi). Платёж обрабатывает площадка по своей политике; проект видит только то, что площадка показывает получателю. Если в сборке для стора будут «чаевые» через встроенные покупки, платёж целиком обрабатывают Apple или Google. Приложение не получает ваших платёжных данных.

### 8. Дети

Приложение не предназначено специально для детей. Без аккаунта к нам приходит только обезличенный счётчик установок (§5.1). Аккаунт необязателен; если в него войти, сервер хранит то, что перечислено в §5.2. Возраст при входе мы не спрашиваем. Удалить аккаунт со всеми этими данными можно в приложении (§5.2). Детские профили и родительский контроль работают локально.

### 9. Безопасность

Секреты хранятся в системном защищённом хранилище (§3). Запросы к внешним сервисам идут по HTTPS там, где сервис его поддерживает. Доступ к серверу вне дома включён по умолчанию, шифруется и без Kinolune+ или ваших собственных настроек ни с кем не соединяется (§4). Об уязвимостях сообщайте по [SECURITY.md](../../.github/SECURITY.md).

### 10. Ваши права

Без аккаунта к нам приходит только обезличенный счётчик установок, его можно выключить (§5.1); остальное хранится у вас, и вы управляете этим сами (§3). С аккаунтом получить свои данные и удалить их можно в приложении в любой момент (§5.2); если войти не получается, напишите нам (§12). Чтобы воспользоваться правами (GDPR и др.) у стороннего сервиса из §4, обратитесь к этому сервису.

### 11. Изменения

Политика меняется только через публичный pull request в репозитории, и история правок видна на GitHub. Если в приложении появится новый внешний сервис, сначала обновится эта политика.

### 12. Контакты

- Вопросы: [GitHub Issues](https://github.com/DenisHumen/kinolune/issues).
- Уязвимости и приватные обращения: [Private Vulnerability Reporting](https://github.com/DenisHumen/kinolune/security/advisories/new).
- Помощь и все способы связи: <https://kinolune.com/ru/support/>.
- Email для обращений по приватности: *будет добавлен владельцем перед публикацией в Google Play (он требует адрес).*

---

<a id="english"></a>

## English version

### 1. Summary

- **Without Kinolune+ we do not know what you watch.** Your library, watch history, searches and passwords stay with you. There are no ads and no tracking.
- **With Kinolune+ cloud sync we are technically able to find out.** It keeps your encrypted profiles, history and sources with the passwords of network folders on our server, and by default we keep the key too: that is how a new device gets everything right after you sign in. We do not look at this data. You can turn the key off (§5.2).
- **An account is optional.** Everything on your devices and your own server works without one. If you sign in, our server keeps your email, the account photo if there is one, an account number, the dates of signing in and the list of your devices; §5.2 names all of it. You can delete all of it in the app.
- Without signing in, the app and your media server tell the project one thing only: an **anonymous install count** once a day. You are told before the first one is sent, and you can turn it off (§5.1).
- Everything stays **on your devices**: in the app, on your own media server or NAS, in your own network shares.
- To fetch artwork, descriptions, subtitles and lyrics, the app **contacts public services directly** (TMDB, AniList, etc.). Those services see your IP address and the request itself; see §4.
- Crash reports are stored **only if you turn them on**, and are sent **only by you, manually**.

### 2. Scope

This policy covers the Kinolune apps on all platforms (iOS, iPadOS, tvOS, macOS, Android, Android TV, Windows, Linux), the Kinolune media server and the NAS OS built on it. All of them are free software under MPL-2.0. The source code is public at <https://github.com/DenisHumen/kinolune>, so every statement here can be verified against the code.

It does not cover the third-party services the app contacts (§4), app stores (Apple, Google, Microsoft) or donation platforms. Each has its own policy.

### 3. Data stored on your devices

| Data | Where | Why |
|---|---|---|
| Library: file paths, titles, matched IDs (TMDB, AniDB, …), artwork, metadata cache | Local SQLite database and cache of the app or your server | Showing your library |
| Watch/listen progress and history, favourites, profiles | Same | "Continue", sync between your own devices |
| For the "For you now" row: which movies and episodes of the library you started on this device and when, and "Not interested" marks; 400 days at most | A separate file in the app's folder. It **never** goes into sync, the cloud, crash reports or system backups | Picks on Home. Turned off and cleared in Settings → Profile → Personal picks |
| Settings | Same | App operation |
| Your sources (SMB, NFS, WebDAV, Plex, Jellyfin, Emby, your server) | Same | Connecting to them |
| **Passwords, tokens and API keys** (shares, Plex/Jellyfin/Emby, Twitch, Trakt, OpenSubtitles, AniDB, your own TMDB/TVDB/LLM keys, …) | **OS secure storage:** Keychain (iOS, iPadOS, tvOS, macOS), Android Keystore, Windows Credential Manager/DPAPI, Secret Service (Linux). If unavailable on Linux, an encrypted file is used and the app warns you | Signing in to your services. Secrets are masked in logs and reports |
| Twitch chat: your conversations (your messages, replies and mentions of you), with no time limit; other messages you saw, for a day at most | Local database and separate files on this device. Conversations reach your other devices, your sync folder or the Kinolune+ cloud only if you turn that on, and only encrypted with the key your family's devices share. If we keep that key (§5.2), we are technically able to open them; if not, we cannot | Searching your conversations; saving can be turned off, and you can delete one message, a conversation with a person or the whole history |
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
| **Last.fm** (ws.audioscrobbler.com), **ListenBrainz** (api.listenbrainz.org) | **Only if you connect** your account there | What plays now and what you listened to: artist, track, album, duration, track number and MusicBrainz ID, time — to your account with that service |
| **Google Drive**, **OneDrive**, **Dropbox**, **MEGA** | **Only if you add** such a storage as a source | Sign-in with the service itself and requests to **your** storage: listing folders and reading files; the app changes nothing there. From Google Drive, OneDrive and Dropbox the app also learns the email or name of that account, to label the source; it is kept with the source on your devices or your server. For MEGA you sign in with your email and password in the app: the password is not sent, only a key computed from it |
| **Plex**, **Jellyfin**, **Emby**, **Nextcloud**, **Subsonic** (and compatible ones such as Navidrome) | If you add such a server | Requests to **your** server; for Plex also sign-in via plex.tv |
| **iroh relays** (the one built into your server or your own; the Kinolune+ relay only with a subscription) | Access to **your** server away from home. It is on by default and can be switched off in the settings | Without Kinolune+ neither the app nor your server contacts our relay. When Kinolune+ ends, the app tells the server as soon as it is near it; until then the server may keep its connection for up to 30 days. With Kinolune+ the app asks us twice a day to admit your device and server, and the server keeps a connection to the relay, also while you are at home; at home films go directly. Connections are end-to-end encrypted between device and server; a relay sees IP addresses, node ids and the amount of encrypted traffic, never content. Traffic through the Kinolune+ relay has a monthly limit, so we keep how many bytes passed on behalf of the account each month: no times, content or who talked to whom, for about three months; deleted with the account |
| **GitHub** (github.com, raw.githubusercontent.com, GitHub Pages, ghcr.io) | Updating anime mapping tables and the signed app config; update checks in non-store builds; NAS OS updates | Plain HTTP file request (IP, User-Agent) |
| **GitHub** (api.github.com, github.com, raw.githubusercontent.com): anime databases | Once a day, unless turned off in Settings → Metadata → "Update the anime database" (on by default): the latest release of anime-offline-database (cedya77, ODbL) is checked and, if newer, downloaded (~6 MB) and verified; the Anime-Lists episode mapping list is refreshed the same way | A direct request from your device with no account, token or device identifier; GitHub sees your IP address and the app's User-Agent |
| **Mozilla** (firefox-settings-attachments.cdn.mozilla.net): title translation models | On by default, can be turned off in Settings → Metadata → "Translate titles for search". Once per language (Russian, Ukrainian), when the library first has a title no database knows; up to 13 MB, in the app not over mobile data | Plain HTTP file request (IP, User-Agent). The translation itself runs on the device; Mozilla does not receive the title |
| **Download hosting** (e.g. Cloudflare R2) | Downloading the NAS OS ISO and updates | Plain HTTP file request |
| **LLM provider** (your own API key only) | **Only if you enable** LLM-assisted matching with your own key | File and folder names to be matched. By default a local model is used or the feature is off |

**Update checks** (GitHub builds only, not store builds): every six hours at most (again after half an hour if there was no answer) and when you press "Check for updates", the app reads the signed release list of its channel from the project site (GitHub Pages, `…github.io/kinolune/updates/`) and the notes of a found release from `api.github.com` (and, while the site has no list for the channel yet, the list itself), straight from your device. The requests carry only the User-Agent `Kinolune` — no account, token, cookie, app version or device identifier; an update file is downloaded from GitHub the same way. You can turn the automatic check off: Settings → About → Updates → "Check for updates automatically".

Sync between **your own** devices goes directly over your local network (mDNS discovery), through your network share (`.Kinolune/state/` files) or through your own server. The project receives nothing.

### 5. What we do not do

- No analytics, advertising, attribution or tracking SDKs.
- No advertising identifiers (IDFA, Android Advertising ID); no tracking across other apps or websites.
- No selling or sharing of your data.
- No account is required: everything that runs on your devices and your own server works without one.

Builds you made yourself and F-Droid builds do not know our server's address: they have neither the count (§5.1) nor the account (§5.2).

### 5.1. Install count

To know how many people use Kinolune and on which platforms, the app and the media server each send the project one mark a day (UTC):

| What | Example | Why |
|---|---|---|
| A random identifier **for one day** | 32 random characters; different ones tomorrow | Not to count one install twice a day. It cannot link two days or identify a person |
| Kind | "app" or "server" | To tell the app from the media server |
| Platform | `windows`, `android_tv`; for the server `linux`, `windows`, `macos` or `docker` | Which platforms to work on |
| Version of the app or the server | `1.2.0` | Which versions are still in use |
| "First mark" | yes, once per install | The number of new installs |

There is nothing else in it: no device name, no account, nothing about your library, sources or viewing. As with any request, the server sees an IP address, but it is not written to the statistics. Against abuse, a fingerprint of the address, the same as in §5.2, is kept separately for up to a day. The hash of the daily identifier is deleted after two days; only totals by day, platform and version remain.

- The count is on by default, but **before the first mark is sent** the app shows a "Counting installs" card on Home with "Got it" and "Turn off". If you leave it unanswered, marks start with the next launch.
- You can turn it off at any time: Settings → Profile → Privacy → "Count this install". Nothing is sent after that.
- The **media server** sends nothing until its administrator answers on the server's web page, in the setup or on the home page: it says what is sent and has a "Count this server" box (on by default). If the server was set up only through the app and nobody opened its web page, no marks are sent.
- You can turn the server's count off with the same box, with `ALPHA_MEDIA_INSTALL_COUNT=off`, or with `install_count = false` in the `[stats]` section of its configuration file.
- Builds without our server's address have no counter at all, and no such setting in the app or on the server's page.

### 5.2. The Kinolune account

The account is free and only for those who have a use for it: Kinolune+ gift codes are added to it, and it is one for all your devices. We have no password of yours: you sign in with Google or Apple in your own browser, and the app never sees your password.

When you open the sign-in screen, the app asks the server which ways to sign in it offers. That request says nothing about you.

What the server keeps once you have signed in:

| What | Why | How long |
|---|---|---|
| An account number (random), the date it was made, and a second random number for stores | To tie your sign-in and devices together; the second one is told to a store when you buy Kinolune+, so that the purchase reaches you | As long as the account exists |
| Who you signed in with (Google or Apple), your number there, your **email**, the dates of the first and the last sign-in | To know you the next time, to answer a support request | As long as the account exists |
| The account photo: a small square our server redraws from your Google photo or from a file you choose; where it came from and when it was set | To show it to you on your devices | Until you change it, remove it or delete the account; backups keep the earlier photo for up to 31 more days. A note that you removed it stays, so that the Google photo does not come back by itself |
| The sign-in: a fingerprint of the session key, when it began and when it ends | To keep you signed in | Until you sign out, or 30 days without use |
| Devices: a public key, the platform (for example `windows`), dates | To tell your devices from someone else's | As long as the account exists. Signing out does not erase this record. Sign one out, or everything at once, in “Settings → Kinolune account → My devices” |
| Kinolune+: until when and where from (a gift, a store) | To know what you may use | As long as the account exists |
| Only with Kinolune+ cloud sync: an encrypted journal of profiles, history, favourites, network sources with their passwords unless you keep a source on this device only, and whatever else you sync. Local folders and personal videos are not sent | So that all your devices show the same | Until you delete it or the account; in backups for up to 31 more days |
| Only with that too: the account key, sealed with a separate secret and kept apart from the journal | So that a device you sign in on gets everything, even while the others are off | Until you turn it off or delete the account; in backups for up to 31 more days |
| Only with Kinolune+ and a server of your own: the node ids (public keys) of your device and your home servers | So that the relay lets in only them | About a week after the last request of the app, then erased |

- For the Kinolune account sign-in we ask Google to confirm the sign-in, for your email address and for your basic profile (`openid`, `email`, `profile`). From the profile we take only the photo: at sign-in the server downloads it and keeps a small copy. Google sends your name along with it; we do not keep it. For this we do not ask for or receive your contacts, Drive or YouTube. Apple gives us no photo. You can change or remove the photo on the account page, and a later sign-in does not undo that. Other users do not see it, and the Kinolune admin panel does not have it. Where a photo was taken and other hidden data of the file are not kept. Google Drive as a source is a separate sign-in, described in §4. The email and the number serve the sign-in and support only, the photo only to show it to you: we do not sell this data, share it, use it for ads or train AI on it.
- The server sees an IP address, as with any request. Against brute force it keeps a fingerprint of it, made with a secret key, for up to a day. The key is not in the database, and the database alone does not give the address back; the address itself is not written down.
- **A new device.** At home your devices find each other by themselves over the home network. All that is visible there is a mark of the account that tells neither who you are nor your account number, and nothing goes to our server. If the new device is not at home and the account has Kinolune+, the server hands its request to your other open apps and forgets it at once. The request is encrypted: we see which devices of the account talked, when, and how much data passed, but not the names of the devices, the pictures you compare or the key. You let the device in on another device of yours. With the account key on, that is not needed: signing in is enough.
- With Kinolune+ **cloud sync goes on by itself** once you have a second device. The app says so and shows a switch. If you turned it off, it does not come back by itself. Its data is encrypted on your device.
- **By default the key to it is also kept by us.** So we are technically able to open your profiles, history, sources and the passwords of your network folders. We do not do that, and we do not sell this data, use it for ads or train AI on it. If you used the cloud before, the app asks first, and the key leaves only after you choose to turn it on. Whoever signs in to your Google or Apple account gets your library too: protect it with two-step sign-in.
- **You can turn the key off** in the account settings. It is erased from the live database at once and from backups within 31 days, and your devices take a new one. We cannot open anything written after that: we see only its size and time. A new device then has to be let in from another one.
- With Kinolune+ you can also control your own devices away from home: the server knows which of them are connected now, hands encrypted commands to them and does not keep these. An address for notifications is on the server only while Kinolune+ lasts; when it ends, the address is deleted within an hour.
- An account banned for abuse keeps the reason and the end of the ban; a fingerprint of the sign-in stays until then, even if the account is deleted.
- Our team keeps a journal of what it does: who opened the card of an account, or changed something in it, and when. The journal is not part of the export. When the account is deleted, its number is erased from the journal.
- The server is rented in the European Union. Backups of the database are kept for up to 31 days.

**Export and delete.** Settings → Kinolune account → "Export my data" saves everything listed here as a file. "Delete account" in the same place erases it from the server at once and from the backups within 31 days. The library, profiles and progress on your devices stay. You can also take Kinolune's access back at Google: <https://myaccount.google.com/connections>.

### 6. Crash reports and diagnostics

- Crash reports are **off by default**. If you enable them, they are stored **locally**.
- File paths, tokens and passwords are automatically removed from reports and logs.
- The app **never sends reports or logs by itself**. To report a problem, you can export a report, review it and attach it **yourself** to a GitHub issue. Published issues are public and fall under GitHub's privacy policy.
- App stores and operating systems may collect their own diagnostics according to your system settings (for example Apple's "Share with App Developers" or Android crash reporting). That is governed by Apple's or Google's policies and controlled in system settings.

### 7. Donations

The project is funded by voluntary donations. Non-store builds link to donation platforms (GitHub Sponsors, Open Collective, Liberapay, Ko-fi). The platform processes the payment under its own policy; the project sees only what the platform shows to recipients. If a store build offers optional tips via in-app purchase, the payment is processed entirely by Apple or Google; the app never receives your payment details.

### 8. Children

The app is not directed specifically at children. Without an account we receive only the anonymous install count (§5.1). An account is optional; once someone signs in, the server keeps what §5.2 lists. We do not ask for an age at sign-in. The account and all this data can be deleted in the app (§5.2). Kids profiles and parental controls work locally.

### 9. Security

Secrets are kept in OS secure storage (§3). Requests to external services use HTTPS where the service supports it. Access to your server away from home is on by default, encrypted, and contacts nobody without Kinolune+ or settings of your own (§4). Report vulnerabilities as described in [SECURITY.md](../../.github/SECURITY.md).

### 10. Your rights

Without an account we receive only the anonymous install count, which you can turn off (§5.1); everything else is with you, and you control it (§3). With an account you can get your data and delete it in the app at any time (§5.2); if you cannot sign in, write to us (§12). To exercise your rights (GDPR, etc.) with a third-party service from §4, contact that service.

### 11. Changes

This policy changes only through a public pull request in the repository, and its history is visible on GitHub. Any new external service is added to this policy before it ships in the app.

### 12. Contact

- Questions: [GitHub Issues](https://github.com/DenisHumen/kinolune/issues).
- Vulnerabilities and private reports: [Private Vulnerability Reporting](https://github.com/DenisHumen/kinolune/security/advisories/new).
- Help and every way to reach us: <https://kinolune.com/en/support/>.
- Privacy contact email: *to be added by the owner before publishing on Google Play, which requires an address.*

---

<a id="ukrainian"></a>

## Українською: акаунт і лічильник установок

Повний текст політики — російською та англійською вище. Тут — усе, що стосується нашого сервера.

- **Без Kinolune+ ми не знаємо, що ви дивитеся.** Медіатека, історія переглядів, пошук і паролі залишаються у вас. Реклами й трекінгу немає.
- **Із хмарною синхронізацією Kinolune+ технічно можемо дізнатися:** ключ до неї типово зберігається й у нас. Його можна вимкнути — див. «Kinolune+» нижче.
- **Обліковий запис необов'язковий і безкоштовний.** Усе на ваших пристроях і вашому сервері працює без нього. Вхід — через Google або Apple у вашому браузері; пароля ми не бачимо.
- **Що зберігає сервер, коли ви увійшли:** випадковий номер облікового запису, дату створення та другий випадковий номер — для магазинів; через кого ви увійшли, ваш номер там, **пошту**, дати першого й останнього входу; фото облікового запису, якщо воно є, — маленький квадрат, який сервер малює наново з фото Google або з вибраного вами файлу, звідки воно й коли поставлене (доки ви його не зміните, не приберете чи не видалите обліковий запис; у резервних копіях попереднє фото лишається ще до 31 дня; позначка «фото прибрано» зберігається, щоб фото Google не повернулося само); відбиток ключа сеансу, його початок і строк (до виходу або 30 днів без використання); пристрої — відкритий ключ, платформа, дати (поки існує обліковий запис: вихід цей запис не стирає); до якого числа діє Kinolune+ і звідки вона. Для входу в обліковий запис ми просимо в Google підтвердження входу, адресу пошти й основні дані профілю (`openid`, `email`, `profile`). З профілю беремо лише фото: під час входу сервер завантажує його й зберігає зменшену копію. Ім'я Google надсилає разом із ним, ми його не зберігаємо. Apple фото не передає. Змінити чи прибрати фото можна на сторінці облікового запису, і наступний вхід цього не змінить. Інші користувачі його не бачать, в адмінці Kinolune його немає. Місце зйомки та інші приховані дані файлу не зберігаються. Пошта й номер потрібні лише для входу й підтримки, фото — лише щоб показати його вам. Ці дані ми не продаємо, не передаємо, не використовуємо для реклами й не навчаємо на них ШІ.
- **IP-адресу** сервер бачить, як за будь-якого запиту; для захисту від перебору до доби зберігає її відбиток, зроблений із секретним ключем. Ключа в базі немає, і за самою базою адресу не відновити; сама адреса не записується.
- **Новий пристрій.** Удома ваші пристрої знаходять один одного самі, домашньою мережею: у ній видно лише мітку облікового запису, за якою не можна впізнати ні вас, ні ваш номер, а на наш сервер нічого не йде. Якщо новий пристрій не вдома, а в обліковому записі є Kinolune+, сервер передає його запит іншим вашим відкритим застосункам і одразу забуває. Запит зашифрований: ми бачимо, які пристрої облікового запису зв'язалися, коли й скільки даних пройшло, але не назви пристроїв, не малюнки для звіряння й не ключ. Впускаєте пристрій ви, на іншому своєму пристрої. Якщо ввімкнено ключ облікового запису, цього не потрібно: досить увійти.
- **Kinolune+.** Хмарна синхронізація вмикається сама, коли у вас є другий пристрій; застосунок скаже про це й покаже вимикач. Якщо ви її вимкнули, сама вона не ввімкнеться. На сервері лежить зашифрований журнал: профілі, історія, вибране, мережеві джерела з паролями, якщо ви не залишили джерело лише на цьому пристрої, та інше, що ви синхронізуєте; локальні папки й особисті відео не надсилаються. **Ключ до нього типово зберігається й у нас**, запечатаний окремим секретом і окремо від журналу: так пристрій, на якому ви ввійшли, отримує все, навіть якщо решта вимкнені. Тому технічно ми можемо відкрити ці дані. Ми цього не робимо, не продаємо їх, не використовуємо для реклами й не навчаємо на них ШІ. Якщо ви користувалися хмарою раніше, застосунок спершу запитає, і ключ піде лише після «Увімкнути». Той, хто ввійде у ваш обліковий запис Google або Apple, теж отримає вашу медіатеку: захистіть його двоетапним входом. **Ключ можна вимкнути** в налаштуваннях облікового запису: він одразу стирається з робочої бази, з резервних копій — не пізніше ніж за 31 день, а ваші пристрої беруть новий. Усе, що записано після цього, ми відкрити не можемо: бачимо лише розмір і час. Новий пристрій тоді потрібно впустити з іншого. Своїми пристроями можна керувати й поза домом: сервер знає, які з них зараз на зв'язку, передає їм зашифровані команди й не зберігає їх. Адреса для сповіщень є на сервері, лише поки діє Kinolune+; коли вона закінчується, адресу видаляють протягом години.
- **Вивантажити й видалити:** «Налаштування → Обліковий запис Kinolune». Видалення стирає все із сервера одразу, з резервних копій — не пізніше ніж за 31 день. Дані на ваших пристроях залишаються. Відбиток входу заблокованого облікового запису залишається до кінця блокування. Сервер орендовано в Європейському Союзі.
- **Журнал команди.** Ми записуємо, хто з нас і коли відкривав картку облікового запису або щось у ньому змінював. До вивантаження журнал не входить; після видалення облікового запису його номер із журналу стирається.
- **Лічильник установок.** Раз на день застосунок і медіасервер повідомляють: тип, платформа, версія, випадкове число на один день і чи це перша позначка. Застосунок попереджає про це до першого надсилання; вимкнути — «Налаштування → Профіль → Конфіденційність».
- У збірках, які ви зібрали самі, та у збірках F-Droid немає ні облікового запису, ні лічильника.
