<!-- SPDX-License-Identifier: MPL-2.0 -->

# Двадцать трудных вопросов

Черновики ответов от 2027-01-01, по фактам из [claims.md](claims.md). Отвечает человек, своими словами. На Hacker News, DOU и форуме Jellyfin вставлять эти тексты нельзя: там запрещены ответы, написанные ИИ. Берите оттуда только факты.

**Как отвечать.** Сначала «да» или «нет», потом причина. Чего не знаем — так и пишем и называем, когда узнаем. О других программах — ничего плохого: люди ими довольны, и это хорошо. Грубость — один спокойный ответ, дальше молчание.

## 1. Зачем ещё один плеер?

**EN.** If what you use works for you, keep it. Kinolune is for people who want one calm place for a folder, a NAS and a media server at once, on several devices, without an account. It also works as a client for a Plex, Jellyfin or Emby server you already run, so you can try it without moving anything.

**RU.** Если ваша программа вас устраивает, не меняйте её. Kinolune для тех, кому нужно одно спокойное место для папки, NAS и медиасервера сразу, на нескольких устройствах и без аккаунта. Он работает и как клиент к вашему серверу Plex, Jellyfin или Emby, так что попробовать можно, никуда не переезжая.

**UK.** Якщо ваша програма вас влаштовує, не міняйте її. Kinolune для тих, кому потрібне одне спокійне місце для папки, NAS і медіасервера одразу, на кількох пристроях і без акаунта. Він працює і як клієнт до вашого сервера Plex, Jellyfin або Emby, тож спробувати можна, нікуди не переїжджаючи.

## 2. Это написал ИИ?

**EN.** Mostly, yes. Nearly every commit is co-written with an AI agent and says so. A person decides what to build, tries the builds and answers for them. Tests run on every change, and the code is open, so please judge it by what you find there. If you avoid such projects, that is a fair choice.

**RU.** По большей части да. Почти каждый коммит написан вместе с ИИ-агентом, и это в нём указано. Что делать, решает человек; он же пробует сборки и отвечает за них. На каждое изменение идут тесты, код открыт — судите по тому, что там найдёте. Если вы таких проектов избегаете, это честный выбор.

**UK.** Здебільшого так. Майже кожен коміт написано разом із ШІ-агентом, і це в ньому вказано. Що робити, вирішує людина; вона ж пробує збірки й відповідає за них. На кожну зміну йдуть тести, код відкритий — судіть з того, що там знайдете. Якщо ви таких проєктів уникаєте, це чесний вибір.

*Владельцу: подтвердить слова «решает», «пробует», «отвечает».*

## 3. А если вы забросите проект?

**EN.** It can happen to any small project. What you keep: your files stay where they are and as they are, the app works at home without our servers, and the code is under MPL-2.0, so others may carry it on. We cannot promise more than that.

**RU.** С маленьким проектом такое может случиться. Что у вас останется: файлы лежат там же и в том же виде, дома приложение работает без наших серверов, а код под MPL-2.0, и продолжить его может кто угодно. Большего обещать не можем.

**UK.** З маленьким проєктом таке може статися. Що у вас залишиться: файли лежать там само й у тому самому вигляді, удома застосунок працює без наших серверів, а код під MPL-2.0, і продовжити його може будь-хто. Більшого обіцяти не можемо.

## 4. Альфа не удалит мои фильмы?

**EN.** Scanning only reads: nothing is renamed, moved or converted. A file is deleted only when you choose to delete it, and you can send it to a trash instead. Still, it is an alpha, so keep a copy of what you cannot replace.

**RU.** Сканирование только читает: ничего не переименовывается, не переносится и не перекодируется. Файл удаляется, только если вы сами это выбрали, и его можно отправить в корзину. И всё же это альфа: храните копию того, что нечем заменить.

**UK.** Сканування тільки читає: нічого не перейменовується, не переноситься й не перекодовується. Файл видаляється, лише якщо ви самі це обрали, і його можна відправити в кошик. І все ж це альфа: тримайте копію того, що нічим замінити.

## 5. Код открыт, зачем подписка?

**EN.** The app runs on your devices and costs us nothing per person, so it is free. A relay, cloud storage and notifications run on servers that we pay for every month. Kinolune+ pays for those. There are free ways to do the main part yourself, and the guide describes them.

**RU.** Приложение работает на ваших устройствах, и каждый новый человек нам ничего не стоит, поэтому оно бесплатное. Ретранслятор, облако и уведомления работают на серверах, за которые мы платим каждый месяц. За них и платит Kinolune+. Главное можно сделать самому и бесплатно, в руководстве написано как.

**UK.** Застосунок працює на ваших пристроях, і кожна нова людина нам нічого не коштує, тому він безкоштовний. Ретранслятор, хмара та сповіщення працюють на серверах, за які ми платимо щомісяця. За них і платить Kinolune+. Головне можна зробити самому й безкоштовно, у посібнику написано як.

## 6. Потом сделаете платным и остальное?

**EN.** No. What runs on your own devices is free and stays free. That is written in the terms and in the project's decisions, and the licence lets anybody take the code and go on without us.

**RU.** Нет. То, что работает на ваших устройствах, бесплатно и таким останется. Это записано в условиях и в решениях проекта, а лицензия позволяет любому взять код и продолжить без нас.

**UK.** Ні. Те, що працює на ваших пристроях, безкоштовне й таким залишиться. Це записано в умовах і в рішеннях проєкту, а ліцензія дозволяє будь-кому взяти код і продовжити без нас.

## 7. Что вы обо мне знаете?

**EN.** Without an account: one anonymous mark a day that says "installed", with the platform, the version and a random number that changes every day. With an account: your e-mail, the dates you signed in and the list of your devices. With Kinolune+ cloud sync we also store your encrypted data and, by default, a key to it. The privacy policy lists every field.

**RU.** Без аккаунта — одну безымянную отметку «установлено» в день: платформа, версия и случайный номер, который завтра будет другим. С аккаунтом — почту, даты входа и список ваших устройств. С облаком Kinolune+ — ещё ваши зашифрованные данные и, по умолчанию, ключ к ним. Каждое поле перечислено в политике приватности.

**UK.** Без акаунта — одну безіменну позначку «встановлено» на день: платформа, версія й випадковий номер, який завтра буде іншим. З акаунтом — пошту, дати входу та список ваших пристроїв. З хмарою Kinolune+ — ще ваші зашифровані дані й, типово, ключ до них. Кожне поле перелічено в політиці конфіденційності.

## 8. Ключ у вас? Тогда это не сквозное шифрование

**EN.** Right, and we do not call it that. While the key is with us, we could technically open your profiles, history and the passwords of network folders. We keep it so that a new phone works when your computer is off. You can turn the key off in the account settings. What is written after that we cannot open, and a new device must then be let in from an old one.

**RU.** Верно, и мы его так не называем. Пока ключ у нас, технически мы могли бы открыть профили, историю и пароли сетевых папок. Ключ нужен, чтобы новый телефон заработал при выключенном компьютере. Его можно выключить в настройках аккаунта. Записанное после этого мы открыть не можем, а новое устройство тогда надо впустить со старого.

**UK.** Так, і ми його так не називаємо. Поки ключ у нас, технічно ми могли б відкрити профілі, історію та паролі мережевих папок. Ключ потрібен, щоб новий телефон запрацював, коли компʼютер вимкнено. Його можна вимкнути в налаштуваннях акаунта. Записане після цього ми відкрити не можемо, а новий пристрій тоді треба впустити зі старого.

## 9. Почему счётчик установок включён сразу?

**EN.** Because a counter that nobody turns on counts nobody, and we wanted one honest number. The app tells you about it before the first mark and has a button to turn it off. If you do not like the default, turn it off in Settings > Profile > Privacy; nothing else changes.

**RU.** Потому что счётчик, который никто не включит, никого не посчитает, а нам нужно одно честное число. Приложение говорит о нём до первой отметки и тут же даёт кнопку «Выключить». Не нравится — выключите: «Настройки > Профиль > Конфиденциальность». Больше ничего не изменится.

**UK.** Бо лічильник, який ніхто не ввімкне, нікого не порахує, а нам потрібне одне чесне число. Застосунок каже про нього до першої позначки й одразу дає кнопку «Вимкнути». Не подобається — вимкніть: «Налаштування > Профіль > Конфіденційність». Більше нічого не зміниться.

## 10. Это же для пиратов?

**EN.** It is a player, like the one that came with your computer. There is no catalogue, no search for downloads and no links to films. It plays files you have: your discs, home videos, purchases without protection, open films. You answer for having the right to them.

**RU.** Это плеер, как тот, что был в вашем компьютере. В нём нет каталога, поиска загрузок и ссылок на фильмы. Он играет файлы, которые у вас есть: свои диски, домашнее видео, покупки без защиты, открытые фильмы. За право на них отвечаете вы.

**UK.** Це плеєр, як той, що був у вашому компʼютері. У ньому немає каталогу, пошуку завантажень і посилань на фільми. Він відтворює файли, які у вас є: свої диски, домашнє відео, покупки без захисту, відкриті фільми. За право на них відповідаєте ви.

## 11. Мне придётся бросить свой медиасервер?

**EN.** No. Add the server as a source, and its films appear in Kinolune next to your folders; for Jellyfin and Emby what you watch is marked there too. Our own server is there for people who do not have one.

**RU.** Нет. Добавьте сервер как источник, и его фильмы появятся в Kinolune рядом с папками; у Jellyfin и Emby просмотренное отметится и там. Наш сервер — для тех, у кого своего нет.

**UK.** Ні. Додайте сервер як джерело, і його фільми зʼявляться в Kinolune поруч із папками; у Jellyfin та Emby переглянуте позначиться й там. Наш сервер — для тих, у кого свого немає.

## 12. Работает без интернета?

**EN.** Playing does: a folder, a NAS and your own server need only your home network, and downloads need nothing at all. Posters, descriptions and subtitle search need the internet, because they come from public databases.

**RU.** Просмотр — да: папке, NAS и своему серверу нужна только домашняя сеть, а скачанному не нужно ничего. Постерам, описаниям и поиску субтитров интернет нужен: они приходят из открытых баз.

**UK.** Перегляд — так: папці, NAS і власному серверу потрібна лише домашня мережа, а завантаженому не потрібно нічого. Постерам, описам і пошуку субтитрів інтернет потрібен: вони надходять із відкритих баз.

## 13. Что с Dolby Vision, Atmos и 4K?

**EN.** 4K plays if the device is strong enough, and HDR shows if the screen supports it. Code for Dolby Vision and for passing sound to a receiver is there, but we have tried it on few real screens and receivers. Tell us your device and the file's format, and we will say honestly whether it was tested.

**RU.** 4K идёт, если хватает сил устройства, HDR — если его умеет экран. Код для Dolby Vision и для передачи звука на ресивер есть, но настоящих экранов и ресиверов мы перепробовали мало. Назовите устройство и формат файла — честно скажем, проверяли ли.

**UK.** 4K іде, якщо вистачає сил пристрою, HDR — якщо його вміє екран. Код для Dolby Vision і для передавання звуку на ресивер є, але справжніх екранів і ресиверів ми перепробували мало. Назвіть пристрій і формат файлу — чесно скажемо, чи перевіряли.

## 14. Почему Windows ругается на установщик?

**EN.** The Windows installer is not signed yet: a certificate costs money and takes time. So Windows shows a blue window; "More info", then "Run anyway". You need not take our word for it: every release has checksums signed with the project's key. The Mac version is notarised by Apple since alpha.32.

**RU.** Установщик для Windows пока не подписан: сертификат стоит денег и времени. Поэтому Windows показывает синее окно: «Подробнее», потом «Выполнить в любом случае». Верить на слово не обязательно: у каждого выпуска есть контрольные суммы, подписанные ключом проекта. Версия для Mac нотаризована Apple, начиная с alpha.32.

**UK.** Інсталятор для Windows поки не підписаний: сертифікат коштує грошей і часу. Тому Windows показує синє вікно: «Докладніше», потім «Усе одно виконати». Вірити на слово не обовʼязково: кожен випуск має контрольні суми, підписані ключем проєкту. Версія для Mac нотаризована Apple, починаючи з alpha.32.

## 15. Где Apple TV, Google Play, F-Droid?

**EN.** Not there yet. Apple TV runs in our tests and comes after iPhone and iPad. Google Play asks a new personal account for a closed test first. F-Droid needs a reproducible build that we have not finished. We do not give dates. On Android you can install the APK from our site today.

**RU.** Пока нет. Apple TV у нас в тестах и выйдет после iPhone и iPad. Google Play от нового личного аккаунта сначала требует закрытый тест. F-Droid нужна воспроизводимая сборка, она не закончена. Дат не называем. На Android уже сегодня можно поставить APK с нашего сайта.

**UK.** Поки немає. Apple TV у нас у тестах і вийде після iPhone та iPad. Google Play від нового особистого акаунта спершу вимагає закритий тест. F-Droid потрібна відтворювана збірка, її не закінчено. Дат не називаємо. На Android уже сьогодні можна встановити APK з нашого сайту.

## 16. А сервер для Windows?

**EN.** There is none. The server runs on Linux, including NAS boxes with Docker, and on a Mac with Docker Desktop. On Windows, share the folder over the network and add it in the app: no server needed.

**RU.** Его нет. Сервер работает на Linux, в том числе на NAS с Docker, и на Mac с Docker Desktop. На Windows откройте папку по сети и добавьте её в приложении: сервер не понадобится.

**UK.** Його немає. Сервер працює на Linux, зокрема на NAS із Docker, і на Mac з Docker Desktop. На Windows відкрийте папку в мережі й додайте її в застосунку: сервер не знадобиться.

## 17. «curl | sh»? Серьёзно?

**EN.** A fair worry. You can read the script first, it is in the repository, or skip it and use the Compose file. The script says what it will do and asks before it does it. The server accepts connections from the home network only and opens no ports on the router. The part that talks to the network cannot change your files; a small separate helper deletes a film when the owner asks for it.

**RU.** Справедливое опасение. Скрипт можно сначала прочитать, он лежит в репозитории, или обойтись без него: есть файл Compose. Скрипт говорит, что сделает, и спрашивает. Сервер принимает подключения только из домашней сети и не открывает порты на роутере. Та его часть, что говорит с сетью, менять файлы не может; фильм удаляет отдельный маленький помощник, когда об этом просит владелец.

**UK.** Слушне побоювання. Скрипт можна спершу прочитати, він лежить у репозиторії, або обійтися без нього: є файл Compose. Скрипт каже, що зробить, і питає. Сервер приймає підключення лише з домашньої мережі й не відкриває портів на роутері. Та його частина, що говорить із мережею, змінювати файли не може; фільм видаляє окремий маленький помічник, коли про це просить власник.

## 18. Это правда открытый код, если есть App Store и подписка?

**EN.** The app, the home server and the system for a home server are public under MPL-2.0. The code of our cloud service is not. At home nothing depends on it, and a build you make yourself has neither the account nor the counter.

**RU.** Приложение, домашний сервер и система для него открыты под MPL-2.0. Код нашего облачного сервиса закрыт. Дома от него ничего не зависит, а в сборке, которую вы сделаете сами, нет ни аккаунта, ни счётчика.

**UK.** Застосунок, домашній сервер і система для нього відкриті під MPL-2.0. Код нашого хмарного сервісу закритий. Удома від нього нічого не залежить, а у збірці, яку ви зробите самі, немає ні акаунта, ні лічильника.

## 19. Вы блокируете рекламу Twitch или качаете эфиры?

**EN.** We do not block ads. In the App Store version, streams play in Twitch's own player, with its ads, and nothing is downloaded. The section is hidden until you turn it on. The build from GitHub can also record and download; whether you may do that depends on Twitch's terms, and that is your decision to make.

**RU.** Рекламу не блокируем. В версии из App Store эфиры играет плеер самого Twitch, с его рекламой, и ничего не скачивается. Раздел скрыт, пока вы его не включите. Сборка с GitHub умеет ещё записывать и скачивать; можно ли это вам, зависит от условий Twitch, и решать вам.

**UK.** Рекламу не блокуємо. У версії з App Store ефіри відтворює плеєр самого Twitch, з його рекламою, і нічого не завантажується. Розділ прихований, поки ви його не ввімкнете. Збірка з GitHub вміє ще записувати й завантажувати; чи можна це вам, залежить від умов Twitch, і вирішувати вам.

## 20. У меня не работает

**EN.** Sorry about that. Which device and version, where is the file, and what did you see? Settings > Diagnostics makes a report; read it before you send it, it goes nowhere by itself. If Kinolune took a film for another one, the file name alone is enough.

**RU.** Простите. Какое устройство и версия, где лежит файл и что вы увидели? Отчёт делает «Настройки > Диагностика»; прочитайте его перед отправкой, сам он никуда не уходит. Если Kinolune принял фильм за другой, хватит одного имени файла.

**UK.** Вибачте. Який пристрій і версія, де лежить файл і що ви побачили? Звіт робить «Налаштування > Діагностика»; прочитайте його перед надсиланням, сам він нікуди не йде. Якщо Kinolune сплутав фільм з іншим, вистачить самої назви файлу.

## Вопросы без готового ответа

На них отвечает только владелец, заранее и письменно:

- **«Есть ли у вас право на данные TMDB в программе с подпиской?»** Письмо TMDB ещё не отправлено (LEGAL-001). До ответа говорить «разбираемся, напишем здесь», а не «всё в порядке».
- **«Почему украинский проект на русском языке?»** Позиция проекта — [ADR-0142](../adr/0142-no-russian-services.md): язык остаётся, российских сервисов нет, два исключения названы. Слова — владельца.
- **«Кто вы?»** Сколько рассказывать о себе, решает он.
