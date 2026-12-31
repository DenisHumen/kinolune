<!-- SPDX-License-Identifier: MPL-2.0 -->

# Kinolune+: включение живой оплаты — чек-лист владельца (SUB-035)

> Решение — [ADR-0233](../adr/0233-kinolune-plus-live-payments-now.md) (живая оплата сразу, продавец — физлицо, позже ФОП). Каналы — [ADR-0208](../adr/0208-store-payments-policy.md) (сторы), [ADR-0218](../adr/0218-paddle-web-checkout.md) (Paddle на сайте), [ADR-0220](../adr/0220-store-purchases-revenuecat.md) (RevenueCat), права — [ADR-0219](../adr/0219-plus-entitlement-token.md), аккаунт — [ADR-0222](../adr/0222-cloud-account-client.md), бэкенд — [ADR-0228](../adr/0228-accounts-achievements-backend-admin.md), домен — [ADR-0226](../adr/0226-domain-kinolune-com-subdomains.md) и [endpoints.md](endpoints.md).

Этот файл — для владельца. Всё, что здесь требует личных, банковских или налоговых данных, делает **только владелец** в кабинетах Paddle, Apple, Google и RevenueCat. Агенты эти данные не видят, не вводят и не хранят. В репозитории — только **имена** переменных и секретов, никогда их значения.

## 0. Как это устроено в коде

Kinolune+ продаётся, только когда выполнены **все** условия:

| Где | Условие | Кто задаёт |
|---|---|---|
| Приложение | Сборка знает адрес бэкенда (`KINOLUNE_ACCOUNT_URL`; одного адреса хватает для входа в аккаунт, [account-release.md](account-release.md)) и он подходит режиму сборки (`KINOLUNE_PLUS_MODE`) | переменные репозитория → `release-app.yml` |
| Приложение | Подписанный удалённый конфиг включил флаг `plus.enabled` | владелец, подписью конфига ([remote-config.md](remote-config.md)) |
| Сайт | Страница оплаты собрана (`SITE_PLUS=1`) в нужном режиме (`SITE_PLUS_MODE`) с токеном этого режима | переменные репозитория → `linux-repo.yml` |
| Бэкенд | Принимает вебхуки и квитанции своего режима | секреты кластера |

Режимы:

- **`sandbox`** (по умолчанию везде: сборки разработчиков, CI, превью). Paddle sandbox, StoreKit sandbox / TestFlight, тестировщики лицензий Google Play, RevenueCat Test Store. Сайт принимает только клиентский токен Paddle `test_…` и пишет «Тестовый режим». Приложение под кнопками пишет «Тестовый режим: деньги не списываются».
- **`live`** — настоящие деньги. Сайт принимает только токен `live_…` и падает при сборке, если не заданы оба id цен и обе подписи цен. Приложение в `live` требует релизную сборку, **ровно** живой бэкенд `https://api.kinolune.com` (тестовый бэкенд на другом поддомене не подходит), непустой `KINOLUNE_PLUS_TOKEN_KEYS` (без ключей права, купленные на сайте или на другом устройстве, не дойдут) и боевые (не `test_…`) ключи RevenueCat. Иначе покупок нет: неверная комбинация ничего не продаёт и магазин не спрашивает. Аккаунт от режима не зависит (SUB-040).
- Обратное тоже закрыто: сборка `sandbox` с адресом живого бэкенда ничего не продаёт, а релизная сборка, чтобы продавать, **обязана** явно задать `KINOLUNE_PLUS_MODE` — забытое `live` выключает продажу, а не продаёт за настоящие деньги под надписью «деньги не списываются».
- Режим приложения и сайта сверяются при оплате: приложение передаёт свой режим странице оплаты (`#…&mode=…`), и страница не откроет Paddle, если он не совпадает с её режимом. Тестовая сборка не заплатит на живом сайте, живая — на тестовом.

Аварийный выключатель: флаг `plus.enabled` → `false` (или kill-switch по версии/платформе). Кнопки покупки, пейвол и значок «Kinolune+» исчезают без релиза и без перезапуска. **Оплаченные подписки при этом продолжают работать.** Строка аккаунта остаётся у всех (сборка с бэкендом), а в store-сборках рядом — «Восстановить покупки» (без кнопки покупки): оплативший на новом устройстве, после переустановки или выхода из аккаунта может войти и вернуть подписку. Флаг управляет только продажей.

Цены живут **только в кабинетах** Paddle, App Store Connect и Google Play и меняются там без релиза. В коде их нет: подписи цен на сайте — тоже переменные сборки.

## 1. Порядок

1. Пройти весь путь в **sandbox**: разделы 2–7 в тестовых кабинетах, затем проверка из раздела 10 в sandbox.
2. Юрист проверил документы (раздел 8).
3. Завести **боевые** значения в тех же местах (разделы 2–7), включить `live` (раздел 9).
4. Живая проверка на минимальную сумму в каждом канале (раздел 10).
5. Только после неё — отметить SUB-035 в ROADMAP.

## 2. Paddle (сайт и full-сборки)

Paddle — продавец для покупателя (merchant of record): он сам считает и платит налоги с продаж и переводит выплаты продавцу.

1. **Аккаунт продавца.** Зарегистрироваться в Paddle Billing как **физлицо** (individual). Пройти проверку продавца (личность, адрес, описание продукта). Paddle проверяет сайт: на `kinolune.com` должны открываться описание Kinolune+, цены, условия подписки, политика возвратов, политика конфиденциальности и контакт поддержки (раздел 8). Поэтому до живого режима сайт должен работать на нашем домене (раздел 6).
2. **Выплаты.** Payouts → указать способ выплат и счёт владельца (сейчас — личный). Эти данные вводит только владелец.
3. **Продукт и цены.** Catalog → Products → «Kinolune+» (налоговая категория — цифровые товары/программное обеспечение по классификации Paddle). Две цены:
   - месячная — **$1,99**, период 1 месяц;
   - годовая — **$19,99**, период 1 год.

   Региональные цены — по желанию, в той же цене (Price overrides). Записать **id цен** (`pri_…`).
4. **Уведомления (webhook).** Developer tools → Notifications → New destination:
   - URL: `https://api.kinolune.com/v1/webhooks/paddle` (для sandbox — адрес тестового бэкенда, раздел 7);
   - события: `transaction.completed`, все `subscription.*`, `adjustment.created`, `adjustment.updated`;
   - **секретный ключ** назначения → секрет бэкенда `KINOLUNE_CLOUD_PADDLE_SECRET`.
5. **API-ключ.** Developer tools → Authentication → API key с правами чтения подписок, транзакций и корректировок и записи корректировок/отмены подписок → `KINOLUNE_CLOUD_PADDLE_API_KEY`.
6. **Клиентский токен.** Developer tools → Authentication → Client-side token: в sandbox он начинается с `test_`, в живом аккаунте — с `live_`. Он публичный по устройству (попадает в страницу), поэтому лежит в **переменной** репозитория `PADDLE_CLIENT_TOKEN`, а не в секрете.
7. **Checkout settings.** Default payment link — страница оплаты сайта (`https://kinolune.com/en/plus/checkout/`, когда сайт переедет на домен); в списке разрешённых доменов — `kinolune.com`.

## 3. App Store Connect (iPhone, iPad, Mac, Apple TV)

1. **Соглашения.** Business (Agreements, Tax, and Banking) → принять **Paid Apps Agreement**.
2. **Банк и налоги.** Там же: банковский счёт для выплат и налоговые формы (для физлица не из США — форма W-8BEN). Данные вводит только владелец.
3. **Группа подписок** «Kinolune+» в приложении, в ней два товара (id — как в [store-purchases.md](store-purchases.md)):
   - `app.kinolune.plus.monthly` — 1 месяц, **$1,99**;
   - `app.kinolune.plus.annual` — 1 год, **$19,99**.

   Для каждого: локализованные название и описание (uk, en, ru), скриншот экрана подписки для ревью. Пробный период (introductory offer) — по решению владельца, в кабинете.
4. **App Store Server Notifications (Version 2).** App Information → App Store Server Notifications. Apple разрешает один адрес на окружение, а он нужен и RevenueCat, и нам. Поэтому: Production URL и Sandbox URL — адреса **RevenueCat** (их показывает RevenueCat в настройках приложения App Store), а в RevenueCat включить пересылку уведомлений Apple (Apple Server Notification Forwarding) на `https://api.kinolune.com/v1/webhooks/apple` (sandbox — на тестовый бэкенд).
5. **Ключ App Store Server API** (Users and Access → Integrations → In-App Purchase): ключ `.p8` → секреты бэкенда `KINOLUNE_CLOUD_APPLE_KEY_FILE`, `KINOLUNE_CLOUD_APPLE_KEY_ID`, `KINOLUNE_CLOUD_APPLE_ISSUER_ID`. Тот же тип ключа (In-App Purchase key) загрузить в RevenueCat.
6. **Sign in with Apple.** Certificates, Identifiers & Profiles:
   - у App ID приложения включить Sign in with Apple;
   - Services ID для входа через браузер, Return URL — `https://api.kinolune.com/v1/auth/apple/browser/callback`; домен `api.kinolune.com` подтвердить;
   - ключ Sign in with Apple (`.p8`) → `KINOLUNE_CLOUD_APPLE_SIGNIN_KEY_FILE`, `KINOLUNE_CLOUD_APPLE_SIGNIN_KEY_ID`; Team ID → `KINOLUNE_CLOUD_APPLE_TEAM_ID`; Services ID → `KINOLUNE_CLOUD_APPLE_SERVICES_ID`; App ID и Services ID → `KINOLUNE_CLOUD_APPLE_AUDIENCES`. App ID `app.kinolune` нужен для системного окна на iPhone, iPad и Mac (SUB-046): без него окно откроется, но вход пойдёт через браузер.
   - Если бэкенд будет писать на скрытые адреса Apple (`privaterelay.appleid.com`) — зарегистрировать домен отправителя в «Sign in with Apple for Email Communication» (нужна SPF-запись, раздел 6).
7. Для тестов sandbox — тестовые учётные записи Sandbox (Users and Access → Sandbox) и TestFlight.

## 4. Google Play Console (Android, Android TV)

1. **Платёжный профиль.** Setup → Payments profile: профиль продавца (сейчас — физлицо), банковский счёт для выплат, налоговые данные. Только владелец. Для новых личных аккаунтов Google требует закрытое тестирование перед выпуском в продакшн — условия смотреть в консоли.
2. **Подписки.** Monetize → Products → Subscriptions:
   - `app.kinolune.plus.monthly`, базовый план с автопродлением 1 месяц, **$1,99**;
   - `app.kinolune.plus.annual`, базовый план 1 год, **$19,99**.

   Региональные цены — автоматическая конвертация Play или вручную. Пробный период — оффер в кабинете, по решению владельца.
3. **RTDN (Real-time developer notifications).** В Play Console можно указать **только одну** тему Pub/Sub. Поэтому тему создаёт RevenueCat, а мы подписываемся на неё же (сверить с актуальной инструкцией RevenueCat «Google Real-Time Developer Notifications» перед настройкой):
   - в RevenueCat → приложение Google Play → Google developer notifications → «Connect to Google» (нужен сервисный аккаунт из п. 4): RevenueCat создаёт тему в GCP-проекте этого сервисного аккаунта и показывает её id;
   - в Play Console → Monetization setup → Real-time developer notifications → вставить **этот** id темы, «Send test notification» — событие должно появиться в RevenueCat;
   - свою тему (`play-rtdn` и т. п.) **не** создавать и в Play Console не указывать — иначе RevenueCat перестанет получать события;
   - наша **push-подписка** на тему RevenueCat (в том же GCP-проекте): endpoint `https://api.kinolune.com/v1/webhooks/google`, включена аутентификация (OIDC-токен) от отдельного сервисного аккаунта, audience — свой; audience → `KINOLUNE_CLOUD_GOOGLE_PUSH_AUDIENCE`, e-mail этого сервисного аккаунта → `KINOLUNE_CLOUD_GOOGLE_PUSH_EMAIL`.
4. **Play Developer API.** Сервисный аккаунт с доступом к финансовым данным и управлению заказами в Play Console (Users and permissions), его JSON → `KINOLUNE_CLOUD_GOOGLE_SERVICE_ACCOUNT_FILE`; тот же тип доступа выдать RevenueCat по его инструкции. Пакет приложения → `KINOLUNE_CLOUD_GOOGLE_PACKAGE`, id товаров → `KINOLUNE_CLOUD_GOOGLE_PRODUCT_IDS`.
5. **Вход Google.** Google Cloud → OAuth consent screen (домен `kinolune.com` подтверждён в Search Console), OAuth-клиенты Android, iOS и Web; redirect URI веб-клиента — `https://api.kinolune.com/v1/auth/google/browser/callback`. Web client id → `KINOLUNE_CLOUD_GOOGLE_WEB_CLIENT_ID` и define сборки `KINOLUNE_GOOGLE_CLIENT_ID`; его secret → `KINOLUNE_CLOUD_GOOGLE_WEB_CLIENT_SECRET`; все наши client id → `KINOLUNE_CLOUD_GOOGLE_AUDIENCES`.
6. Для тестов sandbox — License testing (тестировщики лицензий) и внутренний трек.

## 5. RevenueCat (сторы)

1. Проект «Kinolune», в нём приложения App Store и Google Play (сначала — отдельный тестовый проект или Test Store для sandbox).
2. Подключить ключи сторов: In-App Purchase key Apple (раздел 3.5) и сервисный аккаунт Google (раздел 4.4).
3. **Entitlement** `plus` (то же имя — `KINOLUNE_CLOUD_REVENUECAT_ENTITLEMENT`, по умолчанию `plus`), к нему оба товара обоих сторов.
4. **Offering** `default` с пакетами `$rc_monthly` и `$rc_annual`.
5. **Webhook:** Integrations → Webhooks → URL `https://api.kinolune.com/v1/webhooks/revenuecat`, заголовок Authorization — длинное случайное значение → `KINOLUNE_CLOUD_REVENUECAT_AUTH`. Отдельный вебхук для sandbox-событий — на тестовый бэкенд.
6. **Ключи.**
   - Публичные SDK-ключи (`appl_…`, `goog_…`) попадают в store-сборку как `--dart-define=KINOLUNE_REVENUECAT_APPLE_KEY=…` и `--dart-define=KINOLUNE_REVENUECAT_GOOGLE_KEY=…`. **Конвейера store-сборок пока нет** (раздел 7, «Store-сборки»). Ключи Test Store (`test_…`) — только для sandbox: живая сборка с ними не покажет Kinolune+. Ключи `appl_…`/`goog_…` в sandbox-сборке допустимы (TestFlight и тестировщики лицензий Google платят тестово), но такую сборку нельзя выпускать в продакшн сторов: для продакшна — только `KINOLUNE_PLUS_MODE=live`.
   - Секретный REST-ключ (v2) → `KINOLUNE_CLOUD_REVENUECAT_API_KEY`.
7. Пересылка уведомлений Apple на наш бэкенд — раздел 3.4.

## 6. DNS `kinolune.com`

Записи заводит владелец у регистратора/DNS-провайдера ([ADR-0226](../adr/0226-domain-kinolune-com-subdomains.md), [endpoints.md](endpoints.md)). Для оплаты нужны:

| Имя | Тип | Куда | Зачем |
|---|---|---|---|
| `api` | `A`/`AAAA` (или `CNAME` на балансировщик) | вход (ingress) кластера бэкенда на VPS | аккаунт, права, все вебхуки (`/v1/webhooks/{paddle,apple,google,revenuecat}`), вход через браузер |
| `kinolune.com` | `A`/`AAAA` или `ALIAS` | хостинг сайта | сайт и страница оплаты `/<язык>/plus/checkout/` — Paddle проверяет сайт продавца |
| `www` | `CNAME` → `kinolune.com` или хостинг | хостинг сайта | перенаправление на `kinolune.com` |
| `kinolune.com` | `TXT` | значения, которые выдают Google Search Console, Apple и Paddle | подтверждение домена (OAuth-экран Google, Sign in with Apple, проверка сайта Paddle) |
| `kinolune.com` | `TXT` (SPF), `DKIM`, `DMARC` | по данным почтового сервиса | только если бэкенд шлёт письма (в т. ч. на скрытые адреса Apple) |
| `kinolune.com` | `CAA` | разрешённые центры сертификации | рекомендуется: TLS только от выбранного УЦ |
| `relay` | `A`/`AAAA` | вход (ingress) кластера бэкенда, под ретранслятора | наш ретранслятор (SUB-011): серверы с `relay = "kinolune-plus"` и приложения подписчиков; WebSocket `/relay`, долгие соединения |

Тестовый бэкенд — отдельный экземпляр со своей базой и секретами, например на `api-sandbox.kinolune.com` (`A`/`AAAA` туда же или на отдельный VPS). Живые и тестовые данные не смешиваются. После того как сайт заработает на домене — переключить `KinoluneEndpoints.site` (endpoints.md, п. 3).

## 7. Секреты и переменные: что куда (только имена)

**Переменные репозитория GitHub** (Settings → Secrets and variables → Actions → Variables). Значения публичны по устройству: попадают в страницу или в сборку.

| Имя | Для чего | Sandbox | Live |
|---|---|---|---|
| `SITE_PLUS` | собрать страницу оплаты | `1` | `1` |
| `SITE_PLUS_MODE` | режим сайта | `sandbox` | `live` |
| `PADDLE_CLIENT_TOKEN` | клиентский токен Paddle | `test_…` | `live_…` |
| `PADDLE_PRICE_ANNUAL`, `PADDLE_PRICE_MONTHLY` | id цен (`pri_…`) | цены sandbox-аккаунта | живые цены |
| `PLUS_PRICE_ANNUAL`, `PLUS_PRICE_MONTHLY` | подписи цен на странице | `$19.99`, `$1.99` | `$19.99`, `$1.99` |
| `KINOLUNE_ACCOUNT_URL` | адрес бэкенда в релизных сборках; включает и счётчик установок (SUB-030) — в приложении и в медиасервере: `server.yml` передаёт её бинарникам и образу — до публикации обновить политику и анкеты сторов ([store-privacy.md](../legal/store-privacy.md)) | адрес тестового бэкенда | `https://api.kinolune.com` |
| `KINOLUNE_PLUS_MODE` | режим приложения | `sandbox` (пусто — аккаунт работает, продажи нет) | `live` |
| `KINOLUNE_PLUS_TOKEN_KEYS` | публичные ключи токенов прав (Ed25519, base64url, через запятую) | ключ тестового бэкенда | ключ живого бэкенда |

Сайт публикуется одним набором переменных: пока они в режиме `sandbox`, на сайте тестовая оплата. Переключение на `live` — смена этих переменных и перезапуск `linux-repo.yml`.

`KINOLUNE_ACCOUNT_URL`, `KINOLUNE_PLUS_MODE` и `KINOLUNE_PLUS_TOKEN_KEYS` читает `release-app.yml` — он собирает **только full-флейвор** (GitHub Releases, Linux, Windows, macOS вне App Store). Для этих сборок канал оплаты — Paddle на сайте.

**Store-сборки (App Store, Google Play).** Конвейера для них в репозитории **ещё нет**: ни один workflow не собирает store-флейвор для публикации и не читает ключи RevenueCat. Он появится в задачах PKG-012 (TestFlight) и PKG-011 (Google Play); там ключи RevenueCat положить в секреты окружения `store` в GitHub (`KINOLUNE_REVENUECAT_APPLE_KEY`, `KINOLUNE_REVENUECAT_GOOGLE_KEY`, `KINOLUNE_GOOGLE_CLIENT_ID`) вместе с ключами подписи и публикации из [secrets.md](secrets.md). До этого store-сборку владелец собирает вручную, передав те же define, что и `release-app.yml`, плюс store-флейвор и ключи RevenueCat (значения — из кабинетов, в репозиторий не попадают):

```sh
cd clients/flutter/app
# iPhone/iPad: flutter build ipa; Android: flutter build appbundle
flutter build ipa --release \
  --dart-define=KINOLUNE_FLAVOR=store \
  --dart-define=KINOLUNE_ACCOUNT_URL=… \
  --dart-define=KINOLUNE_PLUS_MODE=live \
  --dart-define=KINOLUNE_PLUS_TOKEN_KEYS=… \
  --dart-define=KINOLUNE_REVENUECAT_APPLE_KEY=… \
  --dart-define=KINOLUNE_REVENUECAT_GOOGLE_KEY=… \
  --dart-define=KINOLUNE_GOOGLE_CLIENT_ID=…
```

Нативная часть store-флейвора (`CARGO_KINOLUNE_FLAVOR=store`) — как в `flavors.yml`. Пока конвейеров PKG-011/PKG-012 нет, каналы App Store и Google Play включаются вручную; Paddle (full-сборки и сайт) от них не зависит.

**Секреты кластера бэкенда** (Kubernetes secrets, по отдельному набору для sandbox и live; полный список — README бэкенда):

- режим и адрес: `KINOLUNE_CLOUD_ENV`, `KINOLUNE_CLOUD_PUBLIC_URL`;
- подписи токенов: `KINOLUNE_CLOUD_SIGNING_KEY`, `KINOLUNE_CLOUD_SERVICE_SIGNING_KEY`, `KINOLUNE_CLOUD_TOMBSTONE_KEY`;
- база: `KINOLUNE_CLOUD_DATABASE_URL`, `KINOLUNE_CLOUD_DATABASE_CA_FILE`;
- Paddle: `KINOLUNE_CLOUD_PADDLE_SECRET`, `KINOLUNE_CLOUD_PADDLE_API_KEY`, `KINOLUNE_CLOUD_PADDLE_PRICE_IDS`;
- RevenueCat: `KINOLUNE_CLOUD_REVENUECAT_AUTH`, `KINOLUNE_CLOUD_REVENUECAT_API_KEY`, `KINOLUNE_CLOUD_REVENUECAT_ENTITLEMENT`;
- Apple: `KINOLUNE_CLOUD_APPLE_ROOT_CA_FILE`, `KINOLUNE_CLOUD_APPLE_BUNDLE_ID`, `KINOLUNE_CLOUD_APPLE_PRODUCT_IDS`, `KINOLUNE_CLOUD_APPLE_KEY_FILE`, `KINOLUNE_CLOUD_APPLE_KEY_ID`, `KINOLUNE_CLOUD_APPLE_ISSUER_ID`, вход — `KINOLUNE_CLOUD_APPLE_AUDIENCES`, `KINOLUNE_CLOUD_APPLE_SERVICES_ID`, `KINOLUNE_CLOUD_APPLE_TEAM_ID`, `KINOLUNE_CLOUD_APPLE_SIGNIN_KEY_ID`, `KINOLUNE_CLOUD_APPLE_SIGNIN_KEY_FILE`;
- Google: `KINOLUNE_CLOUD_GOOGLE_PACKAGE`, `KINOLUNE_CLOUD_GOOGLE_PRODUCT_IDS`, `KINOLUNE_CLOUD_GOOGLE_SERVICE_ACCOUNT_FILE`, `KINOLUNE_CLOUD_GOOGLE_PUSH_AUDIENCE`, `KINOLUNE_CLOUD_GOOGLE_PUSH_EMAIL`, вход — `KINOLUNE_CLOUD_GOOGLE_AUDIENCES`, `KINOLUNE_CLOUD_GOOGLE_WEB_CLIENT_ID`, `KINOLUNE_CLOUD_GOOGLE_WEB_CLIENT_SECRET`.

**Офлайн у владельца:** ключ подписи удалённого конфига (minisign), ключи `.p8` Apple и JSON сервисных аккаунтов до загрузки в секреты.

> **Живого режима бэкенда пока нет:** бэкенд (приватный репозиторий) принимает только `KINOLUNE_CLOUD_ENV=sandbox`. Этот PR серверную часть оплаты не меняет. До шага 9 отдельной задачей в репозитории бэкенда нужно сделать и проверить:
> - живой режим со своими секретами и **раздельными базами** sandbox и live, отдельные адреса API Paddle и App Store, учёт только боевых событий RevenueCat;
> - проверку подлинности всех вебхуков: подпись Paddle (`Paddle-Signature`), JWS Apple (цепочка до корня Apple), заголовок Authorization RevenueCat, OIDC-токен Google Pub/Sub (audience и e-mail сервисного аккаунта);
> - идемпотентность и защиту от повторов: дедупликация по id события, порядок событий;
> - возвраты, отмену, льготный период и billing retry — права выключаются и включаются по событиям каждого канала.
>
> Пока это не сделано и не проверено, утверждения раздела 10 о поведении прав (п. 3–6) — **ожидаемое** поведение, которое проверка и должна подтвердить.

## 8. Документы для юриста

До включения `live` юрист владельца проверяет (SUB-017):

- [условия подписки Kinolune+](../legal/kinolune-plus-terms.md) — сейчас черновик; нужны данные продавца (физлицо, позже ФОП), порядок продления, отмены и **возвратов** (Paddle, Apple, Google — у каждого свои правила);
- [политику конфиденциальности](../legal/privacy-policy.md) — что хранит бэкенд об аккаунте и покупке (ADR-0228), что передаётся Paddle, Apple, Google, RevenueCat;
- [ответы для анкет приватности сторов](../legal/store-privacy.md);
- [пожертвования в сторах](../legal/store-donations.md) — чтобы ссылки на пожертвования не конфликтовали с правилами платежей сторов;
- налоги и валютный контроль физлица, порог перехода на ФОП — зона владельца и юриста, не кода.

Опубликованные версии условий и политики должны открываться на сайте по постоянным адресам: на них ссылаются экран подписки, Paddle и карточки приложения в сторах.

## 9. Включить живую оплату

Когда разделы 2–8 сделаны и sandbox-проверка (раздел 10) прошла:

1. Бэкенд: живой режим сделан и проверен (врезка в конце раздела 7); развернуть живой экземпляр со своими секретами, `api.kinolune.com` отвечает, вебхуки всех четырёх источников доходят (в кабинетах Paddle, RevenueCat и Google есть кнопки «отправить тестовое событие»).
2. Переменные репозитория → значения столбца «Live» (раздел 7).
3. Сайт: перезапустить `linux-repo.yml` (`gh workflow run linux-repo.yml --ref main`). Сборка сама откажется публиковать живую страницу с тестовым токеном или без цен.
4. Приложение: выпустить релиз (`release-app.yml`, full-сборки → Paddle). Store-сборки — вручную или конвейером PKG-011/PKG-012 (раздел 7, «Store-сборки»), с `KINOLUNE_PLUS_MODE=live`. В живом режиме под кнопками нет надписи «Тестовый режим».
5. Удалённый конфиг: в `tools/remote-config/remote-config.next.json` поставить `"plus.enabled": true`, перенести в `config/remote-config.json`, увеличить `serial`, подписать и опубликовать ([remote-config.md](remote-config.md)). Через несколько минут у пользователей новых сборок появятся кнопки покупки.

Остановить продажу срочно: `"plus.enabled": false` (или kill-switch `plus.enabled` по версии и платформе), новая `serial`, подпись. Оплаченное продолжает работать.

## 10. Проверка «живая покупка → права → отмена»

Делает владелец, на своих устройствах и своих платёжных средствах, на **минимальную сумму** — месячный план. Сначала в sandbox (те же шаги, тестовые карты и учётные записи), потом вживую.

Для каждого канала — App Store (iPhone), Google Play (Android) и Paddle (full-сборка на компьютере → страница оплаты на сайте):

1. Войти в облачный аккаунт Kinolune (Apple или Google).
2. Купить месячный план. Сумма в листе стора или оверлее Paddle — $1,99 (или региональная цена).
3. В течение минуты Kinolune+ в приложении активен («Kinolune+ активна, продлится …»), значок «Kinolune+» у платных функций пропал, платные функции доступны.
4. На **втором устройстве** того же аккаунта (другая платформа) Kinolune+ тоже активен — после входа или «Обновить статус».
5. Аварийный выключатель: опубликовать конфиг с `"plus.enabled": false` → кнопки покупки исчезли, подписка и функции остались; на третьем устройстве (или после выхода и входа) вход в аккаунт и «Восстановить покупки» возвращают подписку; вернуть `true`.
6. Отменить подписку (App Store — Настройки → Подписки; Google Play — «Платежи и подписки»; Paddle — ссылка управления подпиской из письма Paddle). Права остаются до конца периода и выключаются после него. Для немедленной проверки в Paddle — полный возврат в кабинете: права должны выключиться сразу (событие `adjustment.*`; если нет — это ошибка живого режима бэкенда, продажи не включать).
7. Записать результат в [test-catalog.md](../qa/test-catalog.md) (строка PLUS-14) с датой.

Когда все три канала прошли — отметить SUB-035 в ROADMAP.

## 11. Переход на ФОП (без релиза приложения)

Ни приложение, ни сайт не знают, кто продавец: данные продавца и выплат живут только в кабинетах. Поэтому переход — без релиза:

1. **Paddle:** обновить данные продавца (business details) на ФОП и пройти повторную проверку, если Paddle её попросит; сменить счёт выплат на счёт ФОП. Продукты, цены, токены и вебхук остаются прежними.
2. **App Store Connect:** в Agreements, Tax, and Banking — счёт ФОП и обновлённые налоговые формы. Если Apple потребует сменить тип аккаунта разработчика (Individual → Organization), это отдельная процедура Apple; приложение и подписки при ней переносятся вместе с аккаунтом. Уточнить с юристом заранее.
3. **Google Play Console:** обновить платёжный профиль (тип и данные продавца, счёт). Подписки и приложение не меняются.
4. **RevenueCat, бэкенд, DNS, переменные репозитория** — без изменений. Секреты меняются, только если новые ключи выдали сами кабинеты (например, новый аккаунт Paddle): тогда обновить их в секретах кластера и переменных репозитория и перезапустить сайт.
5. Обновить данные продавца в [условиях подписки](../legal/kinolune-plus-terms.md) и на сайте.
