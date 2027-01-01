# Анкеты приватности сторов: App Store и Google Play (LEGAL-007)

> Черновик ответов к [политике конфиденциальности](privacy-policy.md) · 2026-11-13. Заполняет владелец в App Store Connect и Play Console (PKG-задачи сторов). **Не юридическая консультация.** Пометка **[проверить]** — решение, которое владельцу нужно подтвердить при заполнении: формулировки правил сторов меняются.
>
> Речь о **store-сборках** (S §6): загрузки Twitch выключены, донат-ссылок нет. Если включатся «чаевые» через IAP (DEC-003), платежи обрабатывает стор, и в анкеты это не попадает.

## 0. Исходные факты

| Факт | Источник |
|---|---|
| До `0.1.0-alpha.30` включительно адреса нашего сервера в сборках нет, данные о пользователях разработчикам не приходят. С `0.1.0-alpha.31` (`KINOLUNE_ACCOUNT_URL` задан) это **уже не так**: счётчик установок, аккаунт, Kinolune+ (§1) | ADR-0136, ADR-0228 |
| SDK аналитики, рекламы и крэш-репортинга нет | ROADMAP §0.3 п. 10 |
| Обезличенный счётчик установок (SUB-030) есть **только в сборках с `KINOLUNE_ACCOUNT_URL`**: включён по умолчанию, до первой отправки — карточка на Главной, выключатель в «Конфиденциальности». Пока адреса нет, данные разработчику не приходят | privacy-policy §5.1, ADR-0228 |
| Crash-отчёты сохраняются локально только по opt-in и отправляются вручную пользователем (через issue на GitHub) | CORE-008, UI-017 |
| Секреты лежат в Keychain и Android Keystore | CORE-007 |
| Приложение само (своим кодом, не через SDK) обращается к TMDB, AniList, Shikimori, OpenSubtitles, SubDL, MusicBrainz, LRCLIB, Twitch и др.; Trakt и AcoustID — только по opt-in; trace.moe (кадры нераспознанного аниме и похожего на аниме, META-031, META-042) — включено по умолчанию, но первые кадры уходят только после одноразового уведомления в приложении, выключается в настройках | privacy-policy §4 |
| Приложение на Apple Watch получает медиатеку только от iPhone пользователя (WatchConnectivity) и само в сеть не ходит; копия на часах — кэш, без App Lock и PIN. На ответы анкеты не влияет: разработчик ничего не получает | privacy-policy §3, EXT-005 |
| Синхронизация — LAN, папка пользователя или сервер пользователя; iroh шифрует соединение от устройства до сервера | S §2 |
| Переписка из чата Twitch (сообщения пользователя, ответы и упоминания) хранится на устройстве без срока, остальной увиденный чат — не дольше суток и только здесь. На другие устройства, в папку пользователя или в облако Kinolune+ она уходит **только после включения** и только зашифрованной ключом семьи. Если включён ключ аккаунта (SUB-051), он хранится и у нас: технически сервер может её открыть. Если выключен, он видит только учётную запись, размер и время (TWI-053; проверено на стенде — `tools/qa/cloud`, сценарии `chat` и `ciphertext`) | privacy-policy §3, [ADR](../adr/NNNN-chat-history.md) |

## 1. App Store — App Privacy («nutrition label»)

**Определения Apple** ([App privacy details](https://developer.apple.com/app-store/app-privacy-details/)):
- *collect* — передача данных с устройства так, что **вы и/или ваши third-party partners** получают к ним доступ дольше, чем нужно для обработки запроса в реальном времени;
- *third-party partners* — аналитика, рекламные сети, сторонние SDK и **другие внешние поставщики, чей код вы добавили** в приложение.

Ответ зависит от сборки. Фраза «данные не собираются» верна **только для варианта А**.

| Вариант | Когда | Ответ |
|---|---|---|
| А | Нет `KINOLUNE_ACCOUNT_URL` (так собраны все сборки до `0.1.0-alpha.30`) | **Data Not Collected** |
| Б | Есть только счётчик (таких сборок нет: адрес включает и аккаунт) | Счётчик установок (таблица ниже) |
| В | Есть `KINOLUNE_ACCOUNT_URL` и вход в аккаунт (с `0.1.0-alpha.31`, SUB-040) | Таблица «Аккаунты и Kinolune+» ниже; строка о покупках — только когда они включены |

**Для первой отправки iPhone и iPad — вариант В целиком.** Анкета одна на карточку приложения, поэтому отвечать надо по самой полной из сборок в сторе. Приложение Apple TV счётчик не отправляет, фото и покупок у него нет: для него шесть типов — Email Address, User ID, Device ID, Product Interaction и Other User Content (облачная синхронизация) и Other Usage Data (просмотр вне дома, SUB-053), все с целью App Functionality. Ответы «Kinolune TV» опубликованы в App Store Connect 2027-01-01.

### Вариант А: Data Not Collected

Обоснование:
- Разработчик никаких данных не получает: в сборке нет адреса нашего сервера.
- SDK третьих сторон, то есть «third-party partners» в смысле Apple, в приложении нет. TMDB, Twitch и другие сервисы вызываются нашим собственным кодом по запросу пользователя, их код в приложение не встроен.
- Crash-отчёты пользователь отправляет сам, вручную, через GitHub, выбирая это каждый раз. Сбор не регулярный и не автоматический.
- Данные, которые собирает Apple (например, «Share with App Developers»), разработчик не декларирует: «You are not responsible for disclosing data collected by Apple». Если владелец начнёт **использовать** крэш-логи из App Store Connect/Xcode Organizer, вопрос стоит перепроверить **[проверить]**.

### Вариант Б: счётчик установок

Задан `KINOLUNE_ACCOUNT_URL` (SUB-030). «Data Not Collected» уже неверно, отвечать так **[проверить]**:

| Категория → тип | Связано с пользователем | Трекинг | Цель |
|---|---|---|---|
| Usage Data → Product Interaction (раз в день: факт запуска, платформа, версия) | Нет | Нет | Analytics |

Apple относит запуски приложения к *Product Interaction*, а не к *Other Usage Data*.

### Вариант В: аккаунты и Kinolune+

По [ADR-0228](../adr/0228-accounts-achievements-backend-admin.md), дополнительно к варианту Б. Сверено 2026-12-31 с адресами, к которым обращается приложение, и с маршрутами сервера:

| Категория → тип | Что это | Связано с пользователем | Трекинг | Цель |
|---|---|---|---|---|
| Contact Info → Email Address | почта от Apple или Google при входе | Да | Нет | App Functionality |
| Identifiers → User ID | номер аккаунта, случайный номер для магазинов | Да | Нет | App Functionality |
| Identifiers → Device ID | ключ устройства, токен пушей | Да | Нет | App Functionality |
| Purchases → Purchase History | подписка: транзакция, подписанная Apple, уходит на наш сервер | Да | Нет | App Functionality |
| Usage Data → Other Usage Data | сколько байт за месяц прошло через ретранслятор Kinolune+ | Да | Нет | App Functionality |
| Usage Data → Product Interaction | история и место просмотра в облачной синхронизации, с ключом аккаунта (SUB-051) | Да | Нет | App Functionality |
| User Content → Other User Content | профили, избранное, сетевые источники с паролями, переписка из чата Twitch, если её синхронизация включена (SUB-051) | Да | Нет | App Functionality |
| User Content → Photos or Videos | фото аккаунта: из Google или выбранное человеком (SUB-042) | Да | Нет | App Functionality |

- На iPhone, iPad и Mac покупка идёт через StoreKit прямо на наш сервер, RevenueCat в этих сборках нет (SUB-016). В Google Play он остаётся; там его данные декларируем мы.
- Достижения и отзывы в таблицу не входят: достижения считаются на устройстве и уходят только в зашифрованной синхронизации (с ключом аккаунта — см. ниже), а формы отзыва в приложении нет.
- Вход через Google просит `openid`, `email` и `profile`. Из `profile` берётся только фото (SUB-042). Имя приходит вместе с ним, сервер его не хранит; нужна ли из-за этого строка Contact Info → Name — **[проверить]**. Apple фото не передаёт.
- **Ключ аккаунта (SUB-051).** По умолчанию ключ облачной синхронизации хранится и у нас, поэтому сквозной её называть нельзя и исключение end-to-end не действует. Строки «Product Interaction» и «Other User Content» обязательны с первой сборки, где ключ уходит, даже если человек может его выключить. Какой тип Apple сочтёт верным для паролей сетевых папок, не проверено **[проверить]**. Манифест приватности нужно дополнить теми же типами.
- Токен пушей уходит на сервер только у аккаунта с Kinolune+ (SUB-040). У остальных Device ID — это открытый ключ устройства.
- Облачная синхронизация у подписчика включается сама, когда у него есть второе устройство, с сообщением и выключателем (SUB-043). Содержимое зашифровано, но ключ по умолчанию хранится и у нас (SUB-051), поэтому его типы в таблице есть. Если ключ выключен, мы видим только учётную запись, размер и время.
- Запрос нового устройства вне дома (SUB-043) проходит через сервер зашифрованным и не хранится. Новых строк в таблице он не требует: Device ID и User ID в ней уже есть.
- Для аккаунтов Apple требует удаление аккаунта из приложения.
- `NSPrivacyCollectedDataTypes` заполнен теми же строками (iPhone, iPad, Mac; у Apple TV — свои шесть). `python3 tools/legal/privacy_manifests.py check` падает, если манифест разошёлся со списком. Меняется таблица — менять и список `APP` или `ACCOUNT` там.

**Синхронизация переписки через облако Kinolune+** (TWI-053, только сборки с `KINOLUNE_ACCOUNT_URL`): содержимое не декларируем — оно зашифровано ключом, которого у нас нет, то есть доступа к нему в смысле определения Apple мы не получаем. Учётная запись Kinolune+ — отдельный вопрос анкеты, эта строка его не решает **[проверить]**.

**Консервативный вариант** — если ревьюер Apple считает провайдеров метаданных «партнёрами» **[проверить]**:

| Категория → тип | Связано с пользователем | Трекинг | Цель |
|---|---|---|---|
| Search History → Search History | Нет | Нет | App Functionality |

Остальные поля: **Tracking — No** (App Tracking Transparency не нужен), **Privacy Policy URL** — ссылка на опубликованную `privacy-policy` (сайт или GitHub), **Account deletion** — для вариантов А и Б не применимо (аккаунтов нет).

Дополнительно для App Store:
- **Privacy manifest** (`PrivacyInfo.xcprivacy`): `NSPrivacyTracking = false`, `NSPrivacyTrackingDomains` пусто, `NSPrivacyCollectedDataTypes` — строки варианта В. Причины **Required Reason API** указаны по факту кода (PKG-013), сверяет `python3 tools/legal/privacy_manifests.py check`, а собранное приложение — `check-binary`. Для `statfs` в SQLite и libmpv (тип файловой системы) точной причины у Apple нет, указана ближайшая — E174.1 **[проверить при первой загрузке]**.
- **Манифест часов** — свой: `clients/apple/WatchApp/Resources/PrivacyInfo.xcprivacy` (такой же у виджета, `Widget/PrivacyInfo.xcprivacy`, EXT-003), данных не собирает, причин Required Reason API нет (EXT-005: возраст картинок хранится в своём файле, даты файлов и `UserDefaults` не читаются). Попал ли он в собранное приложение, ещё не проверено **[проверить при первой сборке]**.
- Строки разрешений: `NSLocalNetworkUsageDescription` и `NSBonjourServices` (mDNS, SMB, наш сервер) — объяснить, что приложение ищет медиасерверы и устройства в домашней сети.

## 2. Google Play — Data safety

**Определения Google** ([Data safety](https://support.google.com/googleplay/android-developer/answer/10787469)):
- *collect* — передача данных **с устройства пользователя** (без оговорки «разработчику»);
- *share* — передача собранных данных третьей стороне. Не считается sharing: передача сервис-провайдеру, по действию пользователя (user-initiated) и т. п.;
- исключения из collection: обработка только на устройстве и сквозное шифрование (end-to-end).

Определение у Google шире, чем у Apple: запросы к TMDB и другим сервисам формально «передача с устройства». Поэтому для Play **рекомендуется консервативный ответ**.

### 2.1. Рекомендуемые ответы

| Вопрос | Ответ |
|---|---|
| Does your app collect or share any of the required user data types? | **Yes** (консервативно; см. 2.3) |
| Is all of the user data collected by your app encrypted in transit? | **Yes** — HTTPS/TLS. **[проверить]**: все ли провайдеры принимают только HTTPS; SMB/NFS в LAN идут к собственным устройствам пользователя, это не «collection» |
| Do you provide a way for users to request that their data is deleted? | **Yes** для сборок с аккаунтом (с `0.1.0-alpha.31`): «Настройки → Аккаунт Kinolune → Удалить аккаунт» стирает данные с сервера сразу, из резервных копий — до 31 дня ([политика](privacy-policy.md) §5.2). Google просит ещё и адрес страницы, где об удалении можно попросить без приложения: её пока нет **[проверить]**. Данные на устройстве удаляются вместе с приложением. В сборках без аккаунта у разработчика данных нет |
| Privacy policy URL | Опубликованная `privacy-policy` |
| Committed to Play Families Policy | Нет (приложение не для детей) |

### 2.2. Типы данных (консервативно)

| Тип данных (Play) | Collected | Shared | Ephemeral | Обязательно / по выбору | Цель | Откуда |
|---|---|---|---|---|---|---|
| App activity → **In-app search history** | Yes | No (user-initiated / сервис-провайдер) | Yes **[проверить]** | Required (без поиска нет распознавания) | App functionality | Запросы к TMDB, AniList, Shikimori и др. |
| App activity → **Other actions** | Yes | No (user-initiated) | No | Optional | App functionality | Trakt: история просмотров в аккаунт пользователя, только если он подключил Trakt |
| Messages → **Other in-app messages** | Yes | No (user-initiated) | Yes | Optional | App functionality | Сообщения в чат Twitch, которые отправляет пользователь |
| Personal info → **User IDs** | Yes | No (user-initiated) | Yes | Optional | App functionality, Account management | Логин или токен пользователя в Twitch, Trakt, OpenSubtitles, AniDB — передаются только самому сервису при входе |
| Audio → **Other audio files** **[проверить]** | Yes | No | Yes | Optional | App functionality | Акустический отпечаток для AcoustID — только при opt-in. Если фича в store-сборке выключена, строку убрать |
| App info and performance → **Other app performance data** **[проверить]** — только сборка с `KINOLUNE_ACCOUNT_URL` (SUB-030) | Yes | No | No | Optional (выключается в настройках) | Analytics | Счётчик установок: платформа, версия, случайный идентификатор одного дня |
| App activity → **Other actions** — облачная синхронизация с ключом аккаунта (SUB-051) | Yes | No | No | Optional (ключ выключается) | App functionality | История и место просмотра, избранное, профили |
| App activity → **Other user-generated content** — она же | Yes | No | No | Optional | App functionality | Сетевые источники с паролями **[проверить тип]** |
| Messages → **Other in-app messages** — она же | Yes | No | No | Optional (по умолчанию выключено) | App functionality | Переписка из чата Twitch, если человек включил её синхронизацию |
| Photos and videos → **Photos** — только сборка с `KINOLUNE_ACCOUNT_URL` (SUB-042) | Yes | No | No | Optional | App functionality, Account management | Фото аккаунта, которое человек выбрал сам: на сервер уходит маленький квадрат, а не файл |

**Не декларируем** (и почему):
- *App info and performance → Crash logs / Diagnostics*: отчёты и логи приложение само не отправляет. Пользователь вручную прикладывает файл к issue на GitHub — это его действие вне приложения.
- *Location*: геолокация не запрашивается. IP-адрес виден сервисам, но не используется для определения местоположения.
- *Device or other IDs*: рекламный ID и Android ID не используются.
- *Financial info*: IAP-«чаевые» обрабатывает Google Play Billing, приложение платёжных данных не видит.
- *(С ключом аккаунта, SUB-051, переписка Twitch в облаке декларируется: см. таблицу.)*
- Синхронизация через iroh: шифрование от устройства до сервера (исключение end-to-end). LAN и папки пользователя — собственная инфраструктура пользователя.

### 2.3. Альтернатива «No data collected»

Её применяют многие open source-клиенты: разработчик данных не получает, а запросы к API идут по прямому действию пользователя. Риск в том, что формально под определение Google такие запросы попадают, и при проверке Google может потребовать исправить форму. Консервативный вариант ничем не ограничивает публикацию, поэтому рекомендуем его. Окончательно выбирает владелец **[проверить]**.

## 3. Чек-лист перед отправкой в сторы

- [ ] Имя из DEC-004 подставлено в политику вместо «project_alpha».
- [ ] Политика опубликована по стабильному URL (сайт SITE или GitHub), не в PDF.
- [ ] Добавлен контактный email для вопросов приватности (нужен Google Play).
- [ ] Ссылка на политику есть в экране «О программе» (UI-016) и в карточках сторов.
- [ ] Список сервисов в §4 политики совпадает с фактическим кодом store-сборки: каждый новый сетевой провайдер сначала добавляется в политику.
- [ ] Если в сборке задан `KINOLUNE_ACCOUNT_URL`: ответы дополнены счётчиком установок (§1, §2.2).
- [ ] `PrivacyInfo.xcprivacy` собран и проверен (Xcode → Privacy Report).
- [ ] Выбран вариант А, Б или В (§1), манифесты и [политика](privacy-policy.md) ему соответствуют. Для вариантов Б и В из политики убрать «нет серверов» и «нет учётных записей».
- [ ] [Шифрование](export-compliance.md) и [заметки для проверяющего](app-review-notes.md) сверены с этой сборкой.

---

## English summary

Draft answers for the App Store "App Privacy" label and the Google Play Data safety form for **store builds** (not legal advice; items marked **[проверить]** need owner confirmation at submission time).

- **App Store:** **"Data Not Collected"** holds only for builds without `KINOLUNE_ACCOUNT_URL`, accounts and RevenueCat (all builds up to `0.1.0-alpha.30`). There the developer receives no data; there are no third-party SDKs ("third-party partners" in Apple's definition means code you add to the app); crash reports are exported manually by the user; data collected by Apple itself is not the developer's to disclose. Conservative alternative: *Search History — not linked to user, no tracking, App Functionality*. Tracking: No. Also ship a `PrivacyInfo.xcprivacy` with no tracking and correct Required Reason API entries.
- **Builds with the install count** (`KINOLUNE_ACCOUNT_URL` is set, SUB-030): "Data Not Collected" no longer holds; declare *Usage Data — Product Interaction, not linked to the user, no tracking, Analytics* (App Store) and *Other app performance data, optional, Analytics* (Google Play).
- **Builds with accounts and Kinolune+** additionally declare, linked to the user and without tracking: Email Address, User ID, Device ID, Purchase History, Photos (the account photo) and Other Usage Data (relay traffic), next to the install count, which is not linked. The privacy manifests list the same types.
- **Cloud sync with the account key** (SUB-051): by default our server also keeps the key, so this is not end-to-end encryption. Declare, linked to the user and without tracking: Product Interaction (watch history), Other User Content (profiles, favourites, network sources with their passwords) and, if the user syncs them, Twitch conversations; in Google Play the matching App activity and Messages rows (**[проверить]**).
- **Google Play:** Google defines "collect" as any transmission off the device, so the recommended conservative answer declares: In-app search history (metadata lookups), Other actions (Trakt, opt-in), Other in-app messages (Twitch chat), User IDs (sign-in to Twitch/Trakt/OpenSubtitles/AniDB), and possibly the AcoustID fingerprint (opt-in). All are for App functionality, none are shared (user-initiated), and all are encrypted in transit. Crash logs, location, device IDs and financial info are not declared. "No data collected" is a possible but riskier alternative.
