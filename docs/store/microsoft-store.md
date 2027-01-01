<!-- SPDX-License-Identifier: MPL-2.0 -->
# Карточка в Microsoft Store (PKG-007)

Тексты готовы к вставке в Partner Center → «Store listings», отдельно для каждого языка. Порядок работы и ответы анкет — [docs/dev/microsoft-store.md](../dev/microsoft-store.md). Пределы Microsoft: описание — 10 000 знаков, краткое описание — 1000 (видны первые 270), до 20 возможностей по 200 знаков, до 7 поисковых слов по 30 знаков. Проверка: `python3 tools/release/store_listing.py`.

| Поле | Значение |
|---|---|
| Имя (product name) | `Kinolune` — то же, что в манифесте пакета |
| Категория | Entertainment |
| Цена | бесплатно |
| Website | `https://kinolune.com/` |
| Support contact info | `https://kinolune.com/en/support/` |
| Privacy policy URL | `https://kinolune.com/en/privacy/` (русская — `/ru/privacy/`, украинская — `/uk/privacy/`) |
| Copyright and trademark info | `2026 Kinolune` |
| Additional license terms | `MPL-2.0: https://github.com/DenisHumen/kinolune/blob/main/LICENSE` |
| What's new in this version | при первой отправке пусто |

Адресов в описании нет: Microsoft просит указывать их в своих полях. Подписка Kinolune+ в описании не названа: в этой сборке её не купить.

## English

### Short description

```text
Point Kinolune at a folder, a NAS or a home server. It finds the posters and descriptions, remembers where you stopped, and plays it all. Free, no ads, no account needed.
```

### Description

```text
Kinolune turns the films, series and music you already have into a library that looks after itself.

Show it where your files are: on this computer, on a network drive at home, or on a media server. Kinolune recognises what each file is, finds the poster, the description, the seasons and episodes, and puts it all on one calm home screen. You do not have to rename anything.

PRESS PLAY
Kinolune plays the usual video files as they are, with no converting first. Subtitles are taken from the file and from the folder next to it, in the size and style you like. It goes on from where you stopped, skips the intro and offers the next episode. A small window stays on top while you do something else.

YOUR MUSIC, TOO
FLAC albums play without gaps between tracks, lyrics follow the song, audiobooks remember your place and your speed.

WHERE YOUR FILES CAN BE
Folders and drives of this computer; network folders over SMB, NFS, WebDAV, SFTP and FTP; Plex, Jellyfin, Emby and Subsonic servers; the free Kinolune server on your own computer or NAS.

FOR THE WHOLE FAMILY
Profiles, each with its own history, and a profile for children protected by a PIN. With a big screen and a gamepad there is a TV mode.

PRIVATE BY DESIGN
No ads and no tracking: we do not see what you watch. No account is needed. Kinolune is free software, and anybody can read its code.

NOTHING AT HAND?
Open the sample library on the first screen and look around.

Kinolune provides no films, series or music and is not affiliated with Plex, Jellyfin or Emby. The screenshots show open films, (c) Blender Foundation.
```

### Product features

```text
Recognises films, series, anime and music and finds posters and descriptions by itself
Plays the usual video files as they are, with subtitles in your size and style
Goes on from where you stopped, skips the intro, offers the next episode
Network folders: SMB, NFS, WebDAV, SFTP, FTP
Works with Plex, Jellyfin, Emby and Subsonic servers
Music without gaps, lyrics, audiobooks
Profiles for the family and a children's profile with a PIN
TV mode for a big screen, a remote and a gamepad
No ads, no tracking, no account needed
Free software with open code
```

### Search terms

```text
video player
media library
home cinema
movies and series
nas player
subtitles
flac music
```

## Українська

### Short description

```text
Покажіть Kinolune папку, NAS або домашній сервер. Він знайде постери й описи, памʼятатиме, де ви зупинились, і все відтворить. Безкоштовно, без реклами й акаунта.
```

### Description

```text
Kinolune перетворює ваші фільми, серіали й музику на медіатеку, яка сама про себе дбає.

Покажіть, де лежать файли: на цьому компʼютері, на мережевому диску вдома або на медіасервері. Kinolune розпізнає кожен файл, знайде постер, опис, сезони й серії та збере все на одному спокійному екрані. Нічого не треба перейменовувати.

НАТИСНІТЬ «ДИВИТИСЯ»
Kinolune відтворює звичні відеофайли як є, без перетворення. Субтитри бере з файлу й з папки поруч, вашого розміру та стилю. Продовжує з того самого місця, пропускає заставку й пропонує наступну серію. Маленьке вікно лишається поверх інших, поки ви зайняті чимось іншим.

І ВАША МУЗИКА
Альбоми FLAC грають без пауз між треками, тексти йдуть за піснею, аудіокниги памʼятають місце й швидкість.

ДЕ МОЖУТЬ БУТИ ФАЙЛИ
Папки й диски цього компʼютера; мережеві папки SMB, NFS, WebDAV, SFTP і FTP; сервери Plex, Jellyfin, Emby і Subsonic; безкоштовний сервер Kinolune на вашому компʼютері чи NAS.

ДЛЯ ВСІЄЇ РОДИНИ
Профілі, у кожного своя історія, і дитячий профіль, захищений PIN-кодом. Для великого екрана й геймпада є режим ТВ.

ПРИВАТНІСТЬ
Без реклами й стеження: ми не бачимо, що ви дивитеся. Акаунт не потрібен. Kinolune — вільна програма, її код може прочитати кожен.

НЕМАЄ ФІЛЬМІВ ПІД РУКОЮ?
Відкрийте демо-медіатеку на першому екрані й роздивіться.

Kinolune не надає фільмів, серіалів чи музики й не повʼязаний із Plex, Jellyfin та Emby. На знімках — відкриті фільми, (c) Blender Foundation.
```

### Product features

```text
Сам розпізнає фільми, серіали, аніме й музику, знаходить постери й описи
Відтворює звичні відеофайли як є, із субтитрами вашого розміру та стилю
Продовжує з того самого місця, пропускає заставку, пропонує наступну серію
Мережеві папки: SMB, NFS, WebDAV, SFTP, FTP
Працює із серверами Plex, Jellyfin, Emby і Subsonic
Музика без пауз, тексти пісень, аудіокниги
Профілі для родини й дитячий профіль із PIN-кодом
Режим ТВ для великого екрана, пульта й геймпада
Без реклами, стеження й акаунта
Вільна програма з відкритим кодом
```

### Search terms

```text
відеоплеєр
медіатека
домашній кінотеатр
фільми та серіали
плеєр для nas
субтитри
музика flac
```

## Русский

### Short description

```text
Покажите Kinolune папку, NAS или домашний сервер. Он найдёт постеры и описания, запомнит, где вы остановились, и всё сыграет. Бесплатно, без рекламы и аккаунта.
```

### Description

```text
Kinolune превращает ваши фильмы, сериалы и музыку в медиатеку, которая сама о себе заботится.

Покажите, где лежат файлы: на этом компьютере, на сетевом диске дома или на медиасервере. Kinolune узнает каждый файл, найдёт постер, описание, сезоны и серии и соберёт всё на одном спокойном экране. Ничего не нужно переименовывать.

НАЖМИТЕ «СМОТРЕТЬ»
Kinolune играет обычные видеофайлы как есть, без преобразования. Субтитры берёт из файла и из папки рядом, вашего размера и стиля. Продолжает с того же места, пропускает заставку и предлагает следующую серию. Маленькое окно остаётся поверх других, пока вы заняты чем-то ещё.

И ВАША МУЗЫКА
Альбомы FLAC играют без пауз между треками, тексты идут за песней, аудиокниги помнят место и скорость.

ГДЕ МОГУТ БЫТЬ ФАЙЛЫ
Папки и диски этого компьютера; сетевые папки SMB, NFS, WebDAV, SFTP и FTP; серверы Plex, Jellyfin, Emby и Subsonic; бесплатный сервер Kinolune на вашем компьютере или NAS.

ДЛЯ ВСЕЙ СЕМЬИ
Профили, у каждого своя история, и детский профиль, защищённый PIN-кодом. Для большого экрана и геймпада есть режим ТВ.

ПРИВАТНОСТЬ
Без рекламы и слежки: мы не видим, что вы смотрите. Аккаунт не нужен. Kinolune — свободная программа, её код может прочитать каждый.

НЕТ ФИЛЬМОВ ПОД РУКОЙ?
Откройте демо-медиатеку на первом экране и осмотритесь.

Kinolune не даёт фильмов, сериалов или музыки и не связан с Plex, Jellyfin и Emby. На снимках — открытые фильмы, (c) Blender Foundation.
```

### Product features

```text
Сам узнаёт фильмы, сериалы, аниме и музыку, находит постеры и описания
Играет обычные видеофайлы как есть, с субтитрами вашего размера и стиля
Продолжает с того же места, пропускает заставку, предлагает следующую серию
Сетевые папки: SMB, NFS, WebDAV, SFTP, FTP
Работает с серверами Plex, Jellyfin, Emby и Subsonic
Музыка без пауз, тексты песен, аудиокниги
Профили для семьи и детский профиль с PIN-кодом
Режим ТВ для большого экрана, пульта и геймпада
Без рекламы, слежки и аккаунта
Свободная программа с открытым кодом
```

### Search terms

```text
видеоплеер
медиатека
домашний кинотеатр
фильмы и сериалы
плеер для nas
субтитры
музыка flac
```
