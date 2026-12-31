<!-- SPDX-License-Identifier: MPL-2.0 -->
# Карточка в App Store: iPhone и iPad (PKG-013)

Тексты готовы к вставке в App Store Connect. Язык по умолчанию — английский (U.S.). Пределы Apple: название и подзаголовок — 30 знаков, рекламный текст — 170, ключевые слова — 100, описание — 4000. Проверка: `python3 tools/release/store_listing.py`.

| Поле | Значение |
|---|---|
| Bundle ID | `app.kinolune` |
| Категория | Photo & Video; вторая — Entertainment |
| Возраст | 13+, анкета сохранена в кабинете 2026-12-31. «Да»: родительский контроль, чужой контент, чат и реклама (Twitch). «Редко»: грубые слова, страх, алкоголь, темы для старших, насилие, оружие. Остальное «нет», неограниченного доступа в сеть нет |
| Цена | бесплатно, внутри подписка Kinolune+ |
| Support URL | en `https://kinolune.com/en/support/`, uk `/uk/support/`, ru `/ru/support/` |
| Marketing URL | `https://kinolune.com/`, `/uk/`, `/ru/` |
| Privacy Policy URL | `https://kinolune.com/en/privacy/`, `/uk/privacy/`, `/ru/privacy/` |
| Условия (EULA) | стандартное соглашение Apple; условия подписки — `https://kinolune.com/en/terms/` в конце описания |
| Copyright | `2026 Kinolune` |

Чужих торговых марок в названии, подзаголовке и ключевых словах нет (правило 2.3.7). В описании они названы только как то, с чем приложение работает.

## English

### Name

```text
Kinolune: Home Media Player
```

### Subtitle

```text
Your films on every screen
```

### Promotional text

```text
Point Kinolune at a folder, a NAS or a home server. It finds the posters and descriptions, remembers where you stopped, and plays it all. Free, no ads, no account needed.
```

### Keywords

```text
video,movie,nas,smb,mkv,subtitles,library,server,webdav,hdr,flac,music,audiobook,streaming,anime
```

### Description

```text
Kinolune turns the films, series and music you already have into a library that looks after itself.

Show it where your files are: on the iPhone or iPad, on a network drive at home, or on a media server. Kinolune recognises what each file is, finds the poster, the description, the seasons and episodes, and puts it all on one calm home screen. You do not have to rename anything.

PRESS PLAY
• Plays the usual video files as they are, with no converting first
• HDR on screens that can show it
• Subtitles inside the file and next to it, with your size and style
• Goes on from where you stopped, on any of your devices
• Skips the intro and offers the next episode
• Picture in picture, AirPlay, downloads for a flight

YOUR MUSIC, TOO
• FLAC albums without gaps between tracks
• Lyrics that follow the song
• Audiobooks that remember your place and your speed

WHERE YOUR FILES CAN BE
• The Files app
• Network folders: SMB, NFS, WebDAV, SFTP, FTP
• Plex, Jellyfin, Emby and Subsonic servers
• The free Kinolune server on your own computer or NAS

FOR THE WHOLE FAMILY
• Profiles, each with its own history
• A profile for children, protected by a PIN

PRIVATE BY DESIGN
• No ads. No tracking. We do not see what you watch
• No account needed
• Free software: anybody can read the code

NOTHING AT HAND?
Open the sample library on the first screen and look around.

KINOLUNE+ (OPTIONAL)
Everything that runs on your own devices is free and stays free. The Kinolune+ subscription is for what our servers do for you: your home library when you are away, sync between your devices through an encrypted cloud, and instant notifications.

Kinolune+ is offered monthly or yearly, with a free first month for new subscribers. Payment is charged to your Apple Account. The subscription renews automatically unless you cancel it at least 24 hours before the end of the current period. Manage or cancel it in Settings > your name > Subscriptions.

Terms: https://kinolune.com/en/terms/
Privacy: https://kinolune.com/en/privacy/

Kinolune provides no films, series or music and is not affiliated with Plex, Jellyfin or Emby. The screenshots show open films, (c) Blender Foundation.
```

## Українська

### Name

```text
Kinolune: домашній медіаплеєр
```

### Subtitle

```text
Ваше кіно на всіх екранах
```

### Promotional text

```text
Покажіть Kinolune папку, NAS або домашній сервер. Він знайде постери й описи, памʼятатиме, де ви зупинились, і все відтворить. Безкоштовно, без реклами й акаунта.
```

### Keywords

```text
відео,фільми,кіно,серіали,nas,smb,mkv,субтитри,медіатека,сервер,webdav,hdr,flac,музика,аніме
```

### Description

```text
Kinolune перетворює ваші фільми, серіали й музику на медіатеку, яка сама про себе дбає.

Покажіть, де лежать файли: на iPhone чи iPad, на мережевому диску вдома або на медіасервері. Kinolune розпізнає кожен файл, знайде постер, опис, сезони й серії та збере все на одному спокійному екрані. Нічого не треба перейменовувати.

НАТИСНІТЬ «ДИВИТИСЯ»
• Відтворює звичні відеофайли як є, без перетворення
• HDR на екранах, які його показують
• Субтитри у файлі й поруч із ним, вашого розміру та стилю
• Продовжує з того самого місця на будь-якому вашому пристрої
• Пропускає заставку й пропонує наступну серію
• Картинка в картинці, AirPlay, завантаження в дорогу

І ВАША МУЗИКА
• Альбоми FLAC без пауз між треками
• Тексти, що йдуть за піснею
• Аудіокниги, які памʼятають місце й швидкість

ДЕ МОЖУТЬ БУТИ ФАЙЛИ
• Застосунок «Файли»
• Мережеві папки: SMB, NFS, WebDAV, SFTP, FTP
• Сервери Plex, Jellyfin, Emby і Subsonic
• Безкоштовний сервер Kinolune на вашому компʼютері чи NAS

ДЛЯ ВСІЄЇ РОДИНИ
• Профілі, у кожного своя історія
• Дитячий профіль, захищений PIN-кодом

ПРИВАТНІСТЬ
• Без реклами й стеження. Ми не бачимо, що ви дивитеся
• Акаунт не потрібен
• Вільна програма: код може прочитати кожен

НЕМАЄ ФІЛЬМІВ ПІД РУКОЮ?
Відкрийте демо-медіатеку на першому екрані й роздивіться.

KINOLUNE+ (ЗА БАЖАННЯМ)
Усе, що працює на ваших пристроях, безкоштовне й таким залишиться. Підписка Kinolune+ — на те, що роблять для вас наші сервери: домашня медіатека, коли ви не вдома, синхронізація пристроїв через зашифровану хмару й миттєві сповіщення.

Kinolune+ можна оформити на місяць або на рік; для нових передплатників перший місяць безкоштовний. Оплата списується з вашого облікового запису Apple. Підписка продовжується автоматично, якщо не скасувати її щонайменше за 24 години до кінця періоду. Керувати нею й скасувати можна в «Параметри > ваше імʼя > Підписки».

Умови: https://kinolune.com/uk/terms/
Конфіденційність: https://kinolune.com/uk/privacy/

Kinolune не надає фільмів, серіалів чи музики й не повʼязаний із Plex, Jellyfin та Emby. На знімках — відкриті фільми, (c) Blender Foundation.
```

## Русский

### Name

```text
Kinolune: домашний медиаплеер
```

### Subtitle

```text
Ваше кино на всех экранах
```

### Promotional text

```text
Покажите Kinolune папку, NAS или домашний сервер. Он найдёт постеры и описания, запомнит, где вы остановились, и всё сыграет. Бесплатно, без рекламы и аккаунта.
```

### Keywords

```text
видео,фильмы,кино,сериалы,nas,smb,mkv,субтитры,медиатека,сервер,webdav,hdr,flac,музыка,аниме
```

### Description

```text
Kinolune превращает ваши фильмы, сериалы и музыку в медиатеку, которая сама о себе заботится.

Покажите, где лежат файлы: на iPhone или iPad, на сетевом диске дома или на медиасервере. Kinolune узнает каждый файл, найдёт постер, описание, сезоны и серии и соберёт всё на одном спокойном экране. Ничего не нужно переименовывать.

НАЖМИТЕ «СМОТРЕТЬ»
• Играет обычные видеофайлы как есть, без преобразования
• HDR на экранах, которые его показывают
• Субтитры в файле и рядом с ним, вашего размера и стиля
• Продолжает с того же места на любом вашем устройстве
• Пропускает заставку и предлагает следующую серию
• Картинка в картинке, AirPlay, загрузки в дорогу

И ВАША МУЗЫКА
• Альбомы FLAC без пауз между треками
• Тексты, которые идут за песней
• Аудиокниги, которые помнят место и скорость

ГДЕ МОГУТ БЫТЬ ФАЙЛЫ
• Приложение «Файлы»
• Сетевые папки: SMB, NFS, WebDAV, SFTP, FTP
• Серверы Plex, Jellyfin, Emby и Subsonic
• Бесплатный сервер Kinolune на вашем компьютере или NAS

ДЛЯ ВСЕЙ СЕМЬИ
• Профили, у каждого своя история
• Детский профиль, защищённый PIN-кодом

ПРИВАТНОСТЬ
• Без рекламы и слежки. Мы не видим, что вы смотрите
• Аккаунт не нужен
• Свободная программа: код может прочитать каждый

НЕТ ФИЛЬМОВ ПОД РУКОЙ?
Откройте демо-медиатеку на первом экране и осмотритесь.

KINOLUNE+ (ПО ЖЕЛАНИЮ)
Всё, что работает на ваших устройствах, бесплатно и таким останется. Подписка Kinolune+ — на то, что делают для вас наши серверы: домашняя медиатека, когда вы не дома, синхронизация устройств через зашифрованное облако и мгновенные уведомления.

Kinolune+ можно оформить на месяц или на год; для новых подписчиков первый месяц бесплатный. Оплата списывается с вашей учётной записи Apple. Подписка продлевается автоматически, если не отменить её минимум за 24 часа до конца периода. Управлять ей и отменить можно в «Настройки > ваше имя > Подписки».

Условия: https://kinolune.com/ru/terms/
Конфиденциальность: https://kinolune.com/ru/privacy/

Kinolune не даёт фильмов, сериалов или музыки и не связан с Plex, Jellyfin и Emby. На снимках — открытые фильмы, (c) Blender Foundation.
```
