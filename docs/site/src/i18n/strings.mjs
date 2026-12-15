// SPDX-License-Identifier: MPL-2.0
// Website texts (SITE-001). Every locale has the same keys; scripts/check.mjs
// fails the build otherwise. Ukrainian is the product's first language,
// Russian and English follow (owner, 2026-11-25).

export const locales = ['uk', 'en', 'ru'];

/** Name of each language in itself, for the language switcher. */
export const languageNames = { uk: 'Українська', en: 'English', ru: 'Русский' };

const repo = 'https://github.com/DenisHumen/kinolune';

export const links = {
  repo,
  releases: `${repo}/releases`,
  discussions: `${repo}/discussions`,
  issues: `${repo}/issues`,
  contributing: `${repo}/blob/main/.github/CONTRIBUTING.md`,
  license: `${repo}/blob/main/LICENSE`,
  roadmap: `${repo}/blob/main/docs/ROADMAP.md`,
};

export const commands = {
  apt: [
    'curl -fsSL https://denishumen.github.io/kinolune/apt/kinolune.sources | sudo tee /etc/apt/sources.list.d/kinolune.sources >/dev/null',
    'sudo apt update && sudo apt install kinolune',
  ],
  dnf: [
    'curl -fsSL https://denishumen.github.io/kinolune/rpm/kinolune.repo | sudo tee /etc/yum.repos.d/kinolune.repo >/dev/null',
    'sudo dnf install kinolune',
  ],
};

export const strings = {
  uk: {
    'meta.title': 'Kinolune — вільний медіаплеєр для дому',
    'meta.description':
      'Фільми, серіали, аніме, музика і Twitch на всіх ваших пристроях — без хмари й акаунтів. Відкритий код, MPL-2.0.',
    'nav.label': 'Розділи сайту',
    'nav.features': 'Можливості',
    'nav.install': 'Встановити',
    'nav.opensource': 'Відкритий код',
    'nav.donate': 'Підтримати',
    'nav.github': 'GitHub',
    'lang.label': 'Мова',
    'skip': 'Перейти до змісту',
    'hero.badge': 'Альфа-версія',
    'hero.title': 'Ваша медіатека. Ваші пристрої. Без хмари.',
    'hero.lead':
      'Kinolune сам розпізнає фільми, серіали й аніме у ваших папках і мережевих дисках та відтворює майже будь-який формат — на компʼютері, телефоні й телевізорі.',
    'hero.download': 'Завантажити',
    'hero.source': 'Код на GitHub',
    'hero.note': 'Безкоштовно і з відкритим кодом. Без реклами, акаунтів і стеження.',
    'features.title': 'Можливості',
    'features.recognition.title': 'Розпізнає сам',
    'features.recognition.text':
      'Точно визначає фільми, серії та аніме за іменами файлів і папок. Постери, описи й порядок серій — без ручної роботи.',
    'features.playback.title': 'Грає майже все',
    'features.playback.text':
      'Майже будь-які відео- та аудіоформати, HDR, субтитри, передача звуку на ресивер без перекодування.',
    'features.sources.title': 'Звідки завгодно',
    'features.sources.text':
      'Локальні папки, SMB, NFS, WebDAV, хмарні диски, Plex, Jellyfin, Emby і власний медіасервер.',
    'features.music.title': 'Музика',
    'features.music.text':
      'Окремий плеєр: mp3, flac, alac, opus, dsd, відтворення без пауз між треками, тексти пісень.',
    'features.twitch.title': 'Twitch',
    'features.twitch.text': 'Ефіри з чатом, записи, улюблені стрімери — в одному застосунку.',
    'features.devices.title': 'Усі пристрої, без хмари',
    'features.devices.text':
      'Linux, Windows, macOS, Android і Android TV. Прогрес і медіатека синхронізуються у вашій домашній мережі, а не через наші сервери.',
    'shots.title': 'Як це виглядає',
    'shots.desktop': 'Головний екран на компʼютері',
    'shots.phone': 'Kinolune на телефоні',
    'shots.tv': 'Kinolune на телевізорі',
    'shots.note': 'На знімках — демо-медіатека з власними обкладинками-заглушками.',
    'install.title': 'Встановити',
    'install.lead':
      'Збірки для всіх платформ — у GitHub Releases: Linux (.deb, .rpm, AppImage), Windows (інсталятор), macOS (.dmg) і Android (APK).',
    'install.releases': 'Усі завантаження',
    'install.linux': 'Linux: з репозиторію, з оновленнями разом із системою',
    'install.apt': 'Ubuntu 24.04+, Debian 13+, Linux Mint 22+ (apt)',
    'install.dnf': 'Дистрибутиви з dnf (RPM)',
    'install.updates':
      'Далі Kinolune оновлюється разом із системою (sudo apt upgrade, sudo dnf upgrade). Пакети .deb і .rpm з релізу додають цей самий репозиторій.',
    'install.copy': 'Копіювати',
    'install.copied': 'Скопійовано',
    'oss.title': 'Відкритий код і приватність',
    'oss.text':
      'Увесь код Kinolune відкритий під ліцензією MPL-2.0. Застосунок працює локально: ваша медіатека, історія переглядів і паролі лишаються на ваших пристроях. У нас немає серверів, які щось про вас знають.',
    'oss.site': 'Цей сайт теж без cookies, лічильників і сторонніх скриптів.',
    'oss.license': 'Ліцензія MPL-2.0',
    'oss.roadmap': 'План розробки',
    'oss.contribute': 'Як долучитися',
    'donate.title': 'Підтримати проєкт',
    'donate.text':
      'Kinolune живе на добровільні пожертви. Майданчики для пожертв ще підключаються — посилання зʼявляться тут. Уже зараз дуже допомагають звіти про помилки, приклади неправильного розпізнавання і pull request’и.',
    'donate.issue': 'Повідомити про помилку',
    'donate.discuss': 'Обговорення',
    'footer.license': 'Kinolune — вільне програмне забезпечення під ліцензією MPL-2.0.',
    'footer.trademarks': 'Назви сторонніх продуктів і сервісів належать їхнім власникам.',
    'notfound.title': 'Сторінку не знайдено',
    'notfound.text': 'Такої сторінки немає. Можливо, посилання застаріло.',
    'notfound.home': 'На головну',
    'nav.docs': 'Довідка',
    'docs.footer': 'Посібник користувача',
    'docs.meta.title': 'Посібник користувача Kinolune',
    'docs.meta.description':
      'Як встановити Kinolune, додати папки й медіасервери, виправити розпізнавання, налаштувати профілі, синхронізацію і власний сервер.',
    'docs.title': 'Посібник користувача',
    'docs.lead':
      'Встановлення, джерела, розпізнавання, перегляд, профілі, пристрої та власний сервер. Посібник оновлюється разом із кодом.',
    'docs.search.label': 'Пошук у посібнику',
    'docs.search.placeholder': 'Пошук у посібнику: SMB, субтитри, PIN…',
    'docs.search.none': 'Нічого не знайдено. Спробуйте інше слово.',
    'docs.search.count': 'Знайдено: {n}',
    'docs.lang.en': 'Цю сторінку ще не перекладено українською — показуємо англійську версію.',
    'docs.lang.ru': 'Цю сторінку ще не перекладено — показуємо російську версію.',
    'docs.source.text': 'Джерело посібника в репозиторії:',
    'docs.source': 'Джерело на GitHub — виправлення вітаються',
    'docs.back': 'Усі розділи посібника',
    'docs.toc': 'На цій сторінці',
    'docs.pager': 'Сусідні розділи',
    'api.footer': 'Документація API',
    'api.meta.title': 'API Kinolune — документація для розробників',
    'api.meta.description':
      'HTTP API медіасервера Kinolune, події WebSocket і протокол синхронізації пристроїв.',
    'api.title': 'Документація API',
    'api.lead':
      'Для тих, хто пише клієнт, скрипт або інтеграцію. Серверів проєкту немає: усе нижче — API медіасервера, який ви запускаєте в себе, і протокол обміну між вашими пристроями.',
    'api.server.title': 'HTTP API сервера',
    'api.server.text':
      'Медіатеки, елементи, пошук, файли й потоки, прогрес, завдання, сімʼя серверів, облікові записи. Сторінку зібрано з openapi.json, який генерується з коду сервера.',
    'api.events.title': 'Події WebSocket',
    'api.events.text':
      'GET /api/v1/events — потік подій у реальному часі: завдання, сканування, зміни медіатек, що зараз грає, нові сервери в мережі.',
    'api.sync.title': 'Протокол синхронізації',
    'api.sync.text':
      'Кадри, версії й сумісність, журнали та курсори, миттєве продовження перегляду, сімʼя пристроїв. Один протокол для LAN, сервера й спільної папки.',
    'api.schemas.title': 'JSON-схеми',
    'api.schemas.text': 'Схеми файлів, які застосунок читає без сервера.',
    'api.schemas.remote': 'Віддалений конфіг (remote-config.json)',
    'api.schemas.releases': 'Відповідь GitHub Releases для оновлень застосунку',
    'api.schemas.channels': 'Канали оновлень Kinolune OS (чернетка)',
    'api.compat.title': 'Версії та сумісність',
    'api.compat.text':
      'Усередині мажорної версії API лише додає поля й ендпоінти. Клієнти й сервери, чиї мажорні версії відрізняються не більш ніж на одну, працюють разом (ADR-0118).',
    'api.json': 'Завантажити openapi.json',
    'api.back': 'Усі розділи API',
    'api.ref.title': 'HTTP API сервера Kinolune',
    'api.ref.description':
      'Довідник HTTP API медіасервера Kinolune: ендпоінти, параметри, відповіді, схеми даних і події WebSocket.',
    'api.ref.lead':
      'Описи ендпоінтів і полів — англійською: сторінка збирається з openapi.json, який генерується з коду сервера. Помилки повертаються як JSON {"error": "…"}.',
    'api.ref.version': 'Версія API',
    'api.ref.auth':
      'Захищені ендпоінти чекають заголовок Authorization: Bearer <токен>. Токен (PASETO v4.public) дають /api/v1/auth/login, /pin, /device і /refresh; він живе 15 хвилин.',
    'api.ref.toc': 'Зміст',
    'api.ref.endpoints': 'Ендпоінти',
    'api.ref.secured': 'Потрібен токен',
    'api.ref.public': 'Без токена',
    'api.ref.websocket': 'WebSocket',
    'api.ref.params': 'Параметри',
    'api.ref.body': 'Тіло запиту',
    'api.ref.responses': 'Відповіді',
    'api.ref.name': 'Назва',
    'api.ref.in': 'Де',
    'api.ref.type': 'Тип',
    'api.ref.required': 'обовʼязкове',
    'api.ref.optional': 'необовʼязкове',
    'api.ref.desc': 'Опис',
    'api.ref.code': 'Код',
    'api.ref.schemas': 'Схеми даних',
    'api.ref.events': 'Події WebSocket',
    'api.ref.events.lead':
      'GET /api/v1/events надсилає текстові кадри JSON, по одній події ServerEvent у кадрі; поле type визначає вид події, решта полів — як у схемі в колонці «Поля». Перший кадр — hello.',
    'api.ref.payload': 'Поля',
    'api.ref.values': 'Значення',
    'api.sync.page.description':
      'Протокол синхронізації пристроїв Kinolune: кадри, версії, журнали, миттєве продовження, сімʼя пристроїв.',
    'api.sync.note': 'Цей документ поки є лише російською.',
    'api.sync.source': 'Джерело на GitHub',
    'plus.meta.title': 'Kinolune+ — оформлення підписки',
    'plus.meta.description': 'Оформлення підписки Kinolune+ на сайті. Оплату приймає Paddle.',
    'plus.sandbox': 'Тестовий режим — гроші не списуються',
    'plus.title': 'Оформити Kinolune+',
    'plus.lead': 'Kinolune+ відкриває функції, яким потрібен наш сервер: доступ поза домом, хмарну синхронізацію, миттєві сповіщення. Підписка прив’язується до акаунта, з якого ви відкрили цю сторінку в застосунку.',
    'plus.plans': 'План підписки',
    'plus.plan.annual': 'Рік',
    'plus.plan.annual.note': 'Вигідніше: одна оплата на рік.',
    'plus.plan.monthly': 'Місяць',
    'plus.plan.monthly.note': 'Можна скасувати будь-коли.',
    'plus.price.tbd': 'Ціну уточнюємо',
    'plus.pay': 'Оплатити',
    'plus.notReady': 'Оплата на сайті ще не налаштована.',
    'plus.noLink': 'Відкрийте цю сторінку з застосунку Kinolune: «Налаштування» → «Оформити Kinolune+». Так підписка потрапить у ваш акаунт.',
    'plus.wrongMode': 'Ця версія застосунку працює з іншим режимом оплати, ніж сайт. Оновіть Kinolune і відкрийте сторінку з застосунку ще раз.',
    'plus.failed': 'Не вдалося відкрити оплату. Перевірте підключення і спробуйте ще раз.',
    'plus.done': 'Оплату прийнято. Підписка з’явиться в застосунку за хвилину.',
    'plus.free': 'Усе локальне в Kinolune безкоштовне назавжди — з підпискою чи без.',
    'plus.privacy': 'Оплату приймає Paddle (продавець для покупця). Дані картки бачить лише Paddle, ми отримуємо тільки факт оплати і план.',
  },
  en: {
    'meta.title': 'Kinolune — a free media player for your home',
    'meta.description':
      'Movies, shows, anime, music and Twitch on all your devices — no cloud, no accounts. Open source, MPL-2.0.',
    'nav.label': 'Site sections',
    'nav.features': 'Features',
    'nav.install': 'Install',
    'nav.opensource': 'Open source',
    'nav.donate': 'Support',
    'nav.github': 'GitHub',
    'lang.label': 'Language',
    'skip': 'Skip to content',
    'hero.badge': 'Alpha',
    'hero.title': 'Your library. Your devices. No cloud.',
    'hero.lead':
      'Kinolune recognises the movies, shows and anime in your folders and network drives by itself and plays almost any format — on your computer, phone and TV.',
    'hero.download': 'Download',
    'hero.source': 'Code on GitHub',
    'hero.note': 'Free and open source. No ads, no accounts, no tracking.',
    'features.title': 'Features',
    'features.recognition.title': 'Recognises by itself',
    'features.recognition.text':
      'Accurately identifies movies, episodes and anime from file and folder names. Posters, plots and episode order with no manual work.',
    'features.playback.title': 'Plays almost anything',
    'features.playback.text':
      'Almost any video and audio format, HDR, subtitles, audio passthrough to your receiver without re-encoding.',
    'features.sources.title': 'From anywhere',
    'features.sources.text':
      'Local folders, SMB, NFS, WebDAV, cloud drives, Plex, Jellyfin, Emby and its own media server.',
    'features.music.title': 'Music',
    'features.music.text':
      'A dedicated player: mp3, flac, alac, opus, dsd, gapless playback, lyrics.',
    'features.twitch.title': 'Twitch',
    'features.twitch.text': 'Live streams with chat, VODs and favourite streamers — in the same app.',
    'features.devices.title': 'Every device, no cloud',
    'features.devices.text':
      'Linux, Windows, macOS, Android and Android TV. Progress and library sync over your home network, not through our servers.',
    'shots.title': 'What it looks like',
    'shots.desktop': 'Home screen on a computer',
    'shots.phone': 'Kinolune on a phone',
    'shots.tv': 'Kinolune on a TV',
    'shots.note': 'The screenshots show a demo library with our own placeholder covers.',
    'install.title': 'Install',
    'install.lead':
      'Builds for every platform are in GitHub Releases: Linux (.deb, .rpm, AppImage), Windows (installer), macOS (.dmg) and Android (APK).',
    'install.releases': 'All downloads',
    'install.linux': 'Linux: from the repository, updated with the system',
    'install.apt': 'Ubuntu 24.04+, Debian 13+, Linux Mint 22+ (apt)',
    'install.dnf': 'Distributions with dnf (RPM)',
    'install.updates':
      'After that Kinolune updates with the system (sudo apt upgrade, sudo dnf upgrade). The .deb and .rpm files from a release add the same repository.',
    'install.copy': 'Copy',
    'install.copied': 'Copied',
    'oss.title': 'Open source and privacy',
    'oss.text':
      'All of Kinolune’s code is open under the MPL-2.0 licence. The app runs locally: your library, watch history and passwords stay on your devices. We have no servers that know anything about you.',
    'oss.site': 'This website has no cookies, counters or third-party scripts either.',
    'oss.license': 'MPL-2.0 licence',
    'oss.roadmap': 'Roadmap',
    'oss.contribute': 'How to contribute',
    'donate.title': 'Support the project',
    'donate.text':
      'Kinolune lives on voluntary donations. Donation platforms are still being set up — the links will appear here. Bug reports, examples of wrong recognition and pull requests already help a lot.',
    'donate.issue': 'Report a bug',
    'donate.discuss': 'Discussions',
    'footer.license': 'Kinolune is free software under the MPL-2.0 licence.',
    'footer.trademarks': 'Names of third-party products and services belong to their owners.',
    'notfound.title': 'Page not found',
    'notfound.text': 'There is no such page. The link may be out of date.',
    'notfound.home': 'Home',
    'nav.docs': 'Guide',
    'docs.footer': 'User guide',
    'docs.meta.title': 'Kinolune user guide',
    'docs.meta.description':
      'How to install Kinolune, add folders and media servers, fix recognition, set up profiles, sync and your own server.',
    'docs.title': 'User guide',
    'docs.lead':
      'Installing, sources, recognition, watching, profiles, devices and your own server. The guide is updated together with the code.',
    'docs.search.label': 'Search the guide',
    'docs.search.placeholder': 'Search the guide: SMB, subtitles, PIN…',
    'docs.search.none': 'Nothing found. Try another word.',
    'docs.search.count': 'Found: {n}',
    'docs.lang.en': 'This page is not translated yet: showing the English version.',
    'docs.lang.ru': 'This page is not translated into English yet: showing the Russian version.',
    'docs.source.text': 'Source of the guide in the repository:',
    'docs.source': 'Source on GitHub — fixes welcome',
    'docs.back': 'All guide sections',
    'docs.toc': 'On this page',
    'docs.pager': 'Neighbouring sections',
    'api.footer': 'API documentation',
    'api.meta.title': 'Kinolune API — developer documentation',
    'api.meta.description':
      'HTTP API of the Kinolune media server, WebSocket events and the device sync protocol.',
    'api.title': 'API documentation',
    'api.lead':
      'For anyone writing a client, a script or an integration. The project runs no servers: everything below is the API of the media server you run yourself and the protocol your own devices speak.',
    'api.server.title': 'Server HTTP API',
    'api.server.text':
      'Libraries, items, search, files and streams, progress, jobs, the server family, accounts. Built from openapi.json, which is generated from the server code.',
    'api.events.title': 'WebSocket events',
    'api.events.text':
      'GET /api/v1/events — a live stream of events: jobs, scans, library changes, what is playing, new servers on the network.',
    'api.sync.title': 'Sync protocol',
    'api.sync.text':
      'Frames, versions and compatibility, logs and cursors, instant resume, the device family. One protocol for the LAN, the server and a shared folder.',
    'api.schemas.title': 'JSON schemas',
    'api.schemas.text': 'Schemas of the files the app reads without a server.',
    'api.schemas.remote': 'Remote config (remote-config.json)',
    'api.schemas.releases': 'GitHub Releases response for app updates',
    'api.schemas.channels': 'Kinolune OS update channels (draft)',
    'api.compat.title': 'Versions and compatibility',
    'api.compat.text':
      'Within a major version the API only adds fields and endpoints. Clients and servers whose major versions differ by at most one work together (ADR-0118).',
    'api.json': 'Download openapi.json',
    'api.back': 'All API sections',
    'api.ref.title': 'Kinolune server HTTP API',
    'api.ref.description':
      'Reference of the Kinolune media server HTTP API: endpoints, parameters, responses, data schemas and WebSocket events.',
    'api.ref.lead':
      'This page is built from openapi.json, which is generated from the server code. Errors come back as JSON {"error": "…"}.',
    'api.ref.version': 'API version',
    'api.ref.auth':
      'Protected endpoints expect an Authorization: Bearer <token> header. The token (PASETO v4.public) comes from /api/v1/auth/login, /pin, /device and /refresh and lives for 15 minutes.',
    'api.ref.toc': 'Contents',
    'api.ref.endpoints': 'Endpoints',
    'api.ref.secured': 'Token required',
    'api.ref.public': 'No token',
    'api.ref.websocket': 'WebSocket',
    'api.ref.params': 'Parameters',
    'api.ref.body': 'Request body',
    'api.ref.responses': 'Responses',
    'api.ref.name': 'Name',
    'api.ref.in': 'In',
    'api.ref.type': 'Type',
    'api.ref.required': 'required',
    'api.ref.optional': 'optional',
    'api.ref.desc': 'Description',
    'api.ref.code': 'Code',
    'api.ref.schemas': 'Data schemas',
    'api.ref.events': 'WebSocket events',
    'api.ref.events.lead':
      'GET /api/v1/events sends JSON text frames, one ServerEvent per frame; the type field names the event and the other fields follow the schema in the «Fields» column. The first frame is hello.',
    'api.ref.payload': 'Fields',
    'api.ref.values': 'Values',
    'api.sync.page.description':
      'The Kinolune device sync protocol: frames, versions, logs, instant resume, the device family.',
    'api.sync.note': 'This document is only in Russian for now.',
    'api.sync.source': 'Source on GitHub',
    'plus.meta.title': 'Kinolune+ — subscribe',
    'plus.meta.description': 'Subscribe to Kinolune+ on the website. Payments are handled by Paddle.',
    'plus.sandbox': 'Test mode — no money is charged',
    'plus.title': 'Get Kinolune+',
    'plus.lead': 'Kinolune+ unlocks the features that need our server: access away from home, cloud sync, instant notifications. The subscription goes to the account you opened this page from in the app.',
    'plus.plans': 'Subscription plan',
    'plus.plan.annual': 'Year',
    'plus.plan.annual.note': 'Better value: one payment a year.',
    'plus.plan.monthly': 'Month',
    'plus.plan.monthly.note': 'Cancel any time.',
    'plus.price.tbd': 'Price to be announced',
    'plus.pay': 'Pay',
    'plus.notReady': 'Payment on the website is not set up yet.',
    'plus.noLink': 'Open this page from the Kinolune app: Settings → Get Kinolune+. That is how the subscription reaches your account.',
    'plus.wrongMode': 'This version of the app uses a different payment mode than the site. Update Kinolune and open this page from the app again.',
    'plus.failed': 'Couldn’t open the payment. Check the connection and try again.',
    'plus.done': 'Payment received. The subscription will appear in the app within a minute.',
    'plus.free': 'Everything local in Kinolune stays free forever, with or without a subscription.',
    'plus.privacy': 'Payments are handled by Paddle (merchant of record). Only Paddle sees your card; we only learn that you paid and for which plan.',
  },
  ru: {
    'meta.title': 'Kinolune — свободный медиаплеер для дома',
    'meta.description':
      'Фильмы, сериалы, аниме, музыка и Twitch на всех ваших устройствах — без облака и аккаунтов. Открытый код, MPL-2.0.',
    'nav.label': 'Разделы сайта',
    'nav.features': 'Возможности',
    'nav.install': 'Установить',
    'nav.opensource': 'Открытый код',
    'nav.donate': 'Поддержать',
    'nav.github': 'GitHub',
    'lang.label': 'Язык',
    'skip': 'Перейти к содержимому',
    'hero.badge': 'Альфа-версия',
    'hero.title': 'Ваша медиатека. Ваши устройства. Без облака.',
    'hero.lead':
      'Kinolune сам распознаёт фильмы, сериалы и аниме в ваших папках и сетевых дисках и воспроизводит почти любой формат — на компьютере, телефоне и телевизоре.',
    'hero.download': 'Скачать',
    'hero.source': 'Код на GitHub',
    'hero.note': 'Бесплатно и с открытым кодом. Без рекламы, аккаунтов и слежки.',
    'features.title': 'Возможности',
    'features.recognition.title': 'Распознаёт сам',
    'features.recognition.text':
      'Точно определяет фильмы, серии и аниме по именам файлов и папок. Постеры, описания и порядок серий — без ручной работы.',
    'features.playback.title': 'Играет почти всё',
    'features.playback.text':
      'Почти любые видео- и аудиоформаты, HDR, субтитры, передача звука на ресивер без перекодирования.',
    'features.sources.title': 'Откуда угодно',
    'features.sources.text':
      'Локальные папки, SMB, NFS, WebDAV, облачные диски, Plex, Jellyfin, Emby и собственный медиасервер.',
    'features.music.title': 'Музыка',
    'features.music.text':
      'Отдельный плеер: mp3, flac, alac, opus, dsd, воспроизведение без пауз между треками, тексты песен.',
    'features.twitch.title': 'Twitch',
    'features.twitch.text': 'Эфиры с чатом, записи, избранные стримеры — в одном приложении.',
    'features.devices.title': 'Все устройства, без облака',
    'features.devices.text':
      'Linux, Windows, macOS, Android и Android TV. Прогресс и медиатека синхронизируются в вашей домашней сети, а не через наши серверы.',
    'shots.title': 'Как это выглядит',
    'shots.desktop': 'Главный экран на компьютере',
    'shots.phone': 'Kinolune на телефоне',
    'shots.tv': 'Kinolune на телевизоре',
    'shots.note': 'На скриншотах — демо-медиатека с собственными обложками-заглушками.',
    'install.title': 'Установить',
    'install.lead':
      'Сборки для всех платформ — в GitHub Releases: Linux (.deb, .rpm, AppImage), Windows (установщик), macOS (.dmg) и Android (APK).',
    'install.releases': 'Все загрузки',
    'install.linux': 'Linux: из репозитория, с обновлениями вместе с системой',
    'install.apt': 'Ubuntu 24.04+, Debian 13+, Linux Mint 22+ (apt)',
    'install.dnf': 'Дистрибутивы с dnf (RPM)',
    'install.updates':
      'Дальше Kinolune обновляется вместе с системой (sudo apt upgrade, sudo dnf upgrade). Пакеты .deb и .rpm из релиза добавляют этот же репозиторий.',
    'install.copy': 'Копировать',
    'install.copied': 'Скопировано',
    'oss.title': 'Открытый код и приватность',
    'oss.text':
      'Весь код Kinolune открыт под лицензией MPL-2.0. Приложение работает локально: ваша медиатека, история просмотров и пароли остаются на ваших устройствах. У нас нет серверов, которые что-то о вас знают.',
    'oss.site': 'Этот сайт тоже без cookies, счётчиков и сторонних скриптов.',
    'oss.license': 'Лицензия MPL-2.0',
    'oss.roadmap': 'План разработки',
    'oss.contribute': 'Как участвовать',
    'donate.title': 'Поддержать проект',
    'donate.text':
      'Kinolune живёт на добровольные пожертвования. Площадки для пожертвований ещё подключаются — ссылки появятся здесь. Уже сейчас очень помогают отчёты об ошибках, примеры неверного распознавания и pull request’ы.',
    'donate.issue': 'Сообщить об ошибке',
    'donate.discuss': 'Обсуждения',
    'footer.license': 'Kinolune — свободное программное обеспечение под лицензией MPL-2.0.',
    'footer.trademarks': 'Названия сторонних продуктов и сервисов принадлежат их владельцам.',
    'notfound.title': 'Страница не найдена',
    'notfound.text': 'Такой страницы нет. Возможно, ссылка устарела.',
    'notfound.home': 'На главную',
    'nav.docs': 'Справка',
    'docs.footer': 'Руководство пользователя',
    'docs.meta.title': 'Руководство пользователя Kinolune',
    'docs.meta.description':
      'Как установить Kinolune, добавить папки и медиасерверы, исправить распознавание, настроить профили, синхронизацию и свой сервер.',
    'docs.title': 'Руководство пользователя',
    'docs.lead':
      'Установка, источники, распознавание, просмотр, профили, устройства и свой сервер. Руководство обновляется вместе с кодом.',
    'docs.search.label': 'Поиск по руководству',
    'docs.search.placeholder': 'Поиск по руководству: SMB, субтитры, PIN…',
    'docs.search.none': 'Ничего не найдено. Попробуйте другое слово.',
    'docs.search.count': 'Найдено: {n}',
    'docs.lang.en': 'Эта страница ещё не переведена на русский — показываем английскую версию.',
    'docs.lang.ru': 'Эта страница ещё не переведена — показываем русскую версию.',
    'docs.source.text': 'Исходник руководства в репозитории:',
    'docs.source': 'Исходник на GitHub — исправления приветствуются',
    'docs.back': 'Все разделы руководства',
    'docs.toc': 'На этой странице',
    'docs.pager': 'Соседние разделы',
    'api.footer': 'Документация API',
    'api.meta.title': 'API Kinolune — документация для разработчиков',
    'api.meta.description':
      'HTTP API медиасервера Kinolune, события WebSocket и протокол синхронизации устройств.',
    'api.title': 'Документация API',
    'api.lead':
      'Для тех, кто пишет клиент, скрипт или интеграцию. Серверов у проекта нет: всё ниже — API медиасервера, который вы запускаете у себя, и протокол обмена между вашими устройствами.',
    'api.server.title': 'HTTP API сервера',
    'api.server.text':
      'Медиатеки, элементы, поиск, файлы и потоки, прогресс, задачи, семья серверов, учётные записи. Страница собрана из openapi.json, который генерируется из кода сервера.',
    'api.events.title': 'События WebSocket',
    'api.events.text':
      'GET /api/v1/events — поток событий в реальном времени: задачи, сканирование, изменения медиатек, что сейчас играет, новые серверы в сети.',
    'api.sync.title': 'Протокол синхронизации',
    'api.sync.text':
      'Кадры, версии и совместимость, журналы и курсоры, мгновенное продолжение просмотра, семья устройств. Один протокол для LAN, сервера и общей папки.',
    'api.schemas.title': 'JSON-схемы',
    'api.schemas.text': 'Схемы файлов, которые приложение читает без сервера.',
    'api.schemas.remote': 'Удалённый конфиг (remote-config.json)',
    'api.schemas.releases': 'Ответ GitHub Releases для обновлений приложения',
    'api.schemas.channels': 'Каналы обновлений Kinolune OS (черновик)',
    'api.compat.title': 'Версии и совместимость',
    'api.compat.text':
      'Внутри major-версии API только добавляет поля и эндпоинты. Клиенты и серверы, чьи major-версии отличаются не больше чем на одну, работают вместе (ADR-0118).',
    'api.json': 'Скачать openapi.json',
    'api.back': 'Все разделы API',
    'api.ref.title': 'HTTP API сервера Kinolune',
    'api.ref.description':
      'Справочник HTTP API медиасервера Kinolune: эндпоинты, параметры, ответы, схемы данных и события WebSocket.',
    'api.ref.lead':
      'Описания эндпоинтов и полей — на английском: страница собирается из openapi.json, который генерируется из кода сервера. Ошибки возвращаются как JSON {"error": "…"}.',
    'api.ref.version': 'Версия API',
    'api.ref.auth':
      'Защищённые эндпоинты ждут заголовок Authorization: Bearer <токен>. Токен (PASETO v4.public) выдают /api/v1/auth/login, /pin, /device и /refresh; он живёт 15 минут.',
    'api.ref.toc': 'Содержание',
    'api.ref.endpoints': 'Эндпоинты',
    'api.ref.secured': 'Нужен токен',
    'api.ref.public': 'Без токена',
    'api.ref.websocket': 'WebSocket',
    'api.ref.params': 'Параметры',
    'api.ref.body': 'Тело запроса',
    'api.ref.responses': 'Ответы',
    'api.ref.name': 'Имя',
    'api.ref.in': 'Где',
    'api.ref.type': 'Тип',
    'api.ref.required': 'обязательное',
    'api.ref.optional': 'необязательное',
    'api.ref.desc': 'Описание',
    'api.ref.code': 'Код',
    'api.ref.schemas': 'Схемы данных',
    'api.ref.events': 'События WebSocket',
    'api.ref.events.lead':
      'GET /api/v1/events шлёт текстовые кадры JSON, по одному событию ServerEvent в кадре; поле type задаёт вид события, остальные поля — по схеме из колонки «Поля». Первый кадр — hello.',
    'api.ref.payload': 'Поля',
    'api.ref.values': 'Значения',
    'api.sync.page.description':
      'Протокол синхронизации устройств Kinolune: кадры, версии, журналы, мгновенное продолжение, семья устройств.',
    'api.sync.note': 'Документ пока только на русском.',
    'api.sync.source': 'Исходник на GitHub',
    'plus.meta.title': 'Kinolune+ — оформление подписки',
    'plus.meta.description': 'Оформление подписки Kinolune+ на сайте. Оплату принимает Paddle.',
    'plus.sandbox': 'Тестовый режим — деньги не списываются',
    'plus.title': 'Оформить Kinolune+',
    'plus.lead': 'Kinolune+ открывает функции, которым нужен наш сервер: доступ вне дома, облачную синхронизацию, мгновенные уведомления. Подписка привязывается к аккаунту, из которого вы открыли эту страницу в приложении.',
    'plus.plans': 'План подписки',
    'plus.plan.annual': 'Год',
    'plus.plan.annual.note': 'Выгоднее: одна оплата в год.',
    'plus.plan.monthly': 'Месяц',
    'plus.plan.monthly.note': 'Можно отменить в любой момент.',
    'plus.price.tbd': 'Цена уточняется',
    'plus.pay': 'Оплатить',
    'plus.notReady': 'Оплата на сайте ещё не настроена.',
    'plus.noLink': 'Откройте эту страницу из приложения Kinolune: «Настройки» → «Оформить Kinolune+». Так подписка попадёт в ваш аккаунт.',
    'plus.wrongMode': 'Эта версия приложения работает с другим режимом оплаты, чем сайт. Обновите Kinolune и откройте страницу из приложения ещё раз.',
    'plus.failed': 'Не удалось открыть оплату. Проверьте подключение и попробуйте ещё раз.',
    'plus.done': 'Оплата принята. Подписка появится в приложении в течение минуты.',
    'plus.free': 'Всё локальное в Kinolune бесплатно навсегда — с подпиской или без.',
    'plus.privacy': 'Оплату принимает Paddle (продавец для покупателя). Данные карты видит только Paddle, мы узнаём только факт оплаты и план.',
  },
};

/** Translator for one locale; an unknown key throws at build time. */
export function useStrings(lang) {
  const dict = strings[lang];
  return (key) => {
    if (!(key in dict)) throw new Error(`site i18n: no "${key}" in ${lang}`);
    return dict[key];
  };
}

/** URL inside the site, respecting the configured base path. */
export function href(path = '') {
  const base = import.meta.env.BASE_URL.replace(/\/?$/, '/');
  return base + path.replace(/^\//, '');
}
