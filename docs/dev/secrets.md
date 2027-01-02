# Политика секретов

> Задача REPO-009. Связано: [SECURITY.md](../../.github/SECURITY.md), [ADR-0004](../adr/0004-no-project-servers-local-sync.md) (своих серверов нет), [ADR-0005](../adr/0005-license-mpl2-dco.md), [условия провайдеров](../legal/providers.md), ROADMAP §0.3 п.10.

Репозиторий публичный. Любая строка, попавшая в git, считается опубликованной навсегда: удаление коммита не помогает, ключ нужно отзывать.

## Правила

1. **В git нет секретов.** Ни ключей, ни токенов, ни паролей, ни приватных сертификатов, ни личных путей и email. Исключение — публичные идентификаторы клиентов (Twitch client_id, Trakt client_id), которые по условиям провайдера не секретны.
2. **Локально** секреты лежат в `.env.local` (в `.gitignore`). Шаблон со всеми переменными — [`.env.example`](../../.env.example); добавили переменную в код — добавьте её туда с заглушкой `changeme`.
3. **В CI** секреты лежат только в GitHub Secrets **окружений** (`release`, `store`), а не в секретах репозитория. Окружения требуют подтверждения владельца (REPO-005), поэтому job из PR до них не доберётся. Это цель; пока выполнена не вся — [«Как есть сейчас»](#как-есть-сейчас).
4. **OIDC вместо долгоживущих ключей** везде, где провайдер умеет: GitHub Actions получает короткий токен на один запуск.
5. **Workflow для PR** запускаются только на `pull_request` (не `pull_request_target`), с `permissions: contents: read` и без секретов (CI-002). Секреты не печатаются в лог и не передаются в шаги со сторонним кодом без нужды.
6. **Ключи провайдеров в сборках** подставляются при сборке из Secrets. Их всё равно можно извлечь из бинаря, поэтому у каждого провайдера есть поле «свой ключ» (см. [providers.md](../legal/providers.md)). Ключи, которые по условиям нельзя раздавать (TheTVDB, MAL), в сборки не попадают вовсе — только ключ пользователя.

## Как есть сейчас

Сверено 2026-12-26 по именам (`gh secret list`, `gh secret list --env release`); значений GitHub не показывает.

- **Секретов в окружении `release` нет.** Ключ подписи релизов `MINISIGN_RELEASE_KEY` и ключи подписи Android (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`) лежат в секретах **репозитория**. Там же `PA_PKG_REPO_GPG_KEY`, `PA_TMDB_API_KEY`, `PA_SUBDL_API_KEY`, `KINOLUNE_TWITCH_CLIENT_ID`, `DOCKERHUB_USERNAME`, `DOCKERHUB_TOKEN`.
- **Что это значит.** Задача `sign` по-прежнему ждёт подтверждения владельца, но сам ключ окружение не защищает. PR из форков секретов не получают, записывать в репозиторий может только владелец.
- **Окружения (проверено 2026-12-31):** `release` — ревьюер есть, только теги `app-v*` и ветка `main`; `store` — ревьюер есть, только ветка `main`; `os-release` есть.
- **Что сделать (владелец), не во время выпуска:** проверить, что исходный файл ключа под рукой; добавить `MINISIGN_RELEASE_KEY` в окружение `release` и ограничить его тегами `app-v*`; когда выпуск, подписанный оттуда, проверен, удалить секрет репозитория. Шаги — [packaging/app/README.md](../../packaging/app/README.md), пункт 6. Для ключей Android и пакетов сначала нужна правка workflow — это отдельное решение владельца.

Таблица ниже описывает, где секрет **должен** лежать.

## Где какие секреты живут

| Секрет | Где хранится | Кто использует | Примечание |
|---|---|---|---|
| Личные ключи разработчика к TMDB, Fanart.tv, OpenSubtitles, Subdl, AcoustID | `.env.local` разработчика | локальные сборки и тесты | имена переменных — в `.env.example` |
| Ключи проекта к TMDB, Fanart.tv, OpenSubtitles, AcoustID | Secrets окружений `release` и `store` | релизные сборки (PKG) | регистрирует владелец (LEGAL-002) |
| Ключ проекта к TMDB (`PA_TMDB_API_KEY`) для серверов | Secret репозитория | сервер для Docker и Linux (`server.yml`), образ и ISO Kinolune OS (`distro.yml`, `distro-iso.yml`); без него сервер не находит обложек | добавлен владельцем |
| Ключ проекта Subdl (`PA_SUBDL_API_KEY`, PLAY-016) | Secret репозитория (виден всем окружениям) | релизные сборки: `CARGO_PA_SUBDL_API_KEY` в `release-app.yml` | добавлен владельцем |
| Личные ключи разработчика к TMDB, Fanart.tv, OpenSubtitles, AcoustID, Last.fm | `.env.local` разработчика | локальные сборки и тесты | имена переменных — в `.env.example` |
| Ключи проекта к TMDB, Fanart.tv, OpenSubtitles, AcoustID, Last.fm (`PA_LASTFM_API_KEY`, `PA_LASTFM_SECRET`, MUS-015) | Secrets окружений `release` и `store` | релизные сборки (PKG) | регистрирует владелец (LEGAL-002) |
| Twitch client_id, Trakt client_id, LRCLIB App-Id, AniDB client | можно в открытом виде (конфиг сборки) | клиенты | **не секреты**; Twitch client secret не заводим никогда |
| OAuth client id облаков (NET-017): `PA_GDRIVE_CLIENT_ID`, `PA_ONEDRIVE_CLIENT_ID`, `PA_DROPBOX_CLIENT_ID`; `PA_GDRIVE_CLIENT_SECRET`; ключ приложения MEGA `PA_MEGA_APP_KEY` | Secrets окружений `release` и `store` (в сборку — как `CARGO_PA_*`, см. `release-app.yml`); у разработчика — `.env.local` | ядро (`pa-cloud`), вшиваются при сборке | client id **не секреты** (публичные клиенты с PKCE), в Secrets — чтобы не держать в git. Secret Google-клиента «Desktop app» по RFC 8252 §8.5 не конфиденциален, но в git тоже не кладём. Пусто — пользователь вводит свой client ID. Регистрация — ниже |
| Trakt app (SYNC-011): `PA_TRAKT_CLIENT_ID`, необязательный `PA_TRAKT_CLIENT_SECRET` | Secrets окружений `release` и `store` (в сборку — `CARGO_PA_TRAKT_*`, как ключ TMDB) | ядро (`pa-trakt`) | client_id публичен; secret Trakt пометил устаревшим для входа пользователя, а в open source приложении он **не секрет** (как у десктопных клиентов Google): храним в Secrets только чтобы не светить в git. Без них пользователь вводит свой Client ID в расширенных настройках. Регистрирует владелец |
| Ключ подписи APK (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`) | **Пока секреты репозитория** | `release-app.yml`, сборка APK | перенос в окружение — решение владельца, нужна правка workflow |
| Android upload keystore и пароли | Secrets окружения `store` | сборка AAB для Google Play | Play App Signing: ключ подписи приложения хранит Google |
| Google Play publishing | OIDC → Workload Identity Federation (GCP) | загрузка в Play | без JSON-ключа сервисного аккаунта, если возможно |
| Подпись и нотаризация macOS (PKG-008): `APPLE_DEVELOPER_ID_P12`, `APPLE_DEVELOPER_ID_P12_PASSWORD`, `APPLE_NOTARY_KEY`, `APPLE_NOTARY_KEY_ID`, `APPLE_NOTARY_ISSUER_ID` | Secrets окружения `release` | `release-app.yml`, задачи `apple-preflight` и `macos-sign`, только на теге | все пять или ни одного: без них подпись ad-hoc, часть — релиз останавливается. Как завести — [apple-release.md](apple-release.md) |
| TestFlight (PKG-012): `APPLE_DISTRIBUTION_P12`, `APPLE_DISTRIBUTION_P12_PASSWORD`, `APP_STORE_CONNECT_KEY`, `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`, профили `APPLE_PROFILE_IOS_APP`, `APPLE_PROFILE_IOS_REMOTE_ACTIVITY`, `APPLE_PROFILE_IOS_PUSH_TEXT`, `APPLE_PROFILE_TVOS_APP`, `APPLE_PROFILE_TVOS_TOPSHELF` | Secrets окружения `store` | `testflight.yml`, задачи `preflight` и `upload`, только вручную с `main` | сборка идёт в задачах без этих секретов. Ключ API здесь и ключ нотаризации — два разных ключа: окружение видит только свой |
| Подпись Windows (Azure Trusted Signing) | OIDC → federated credential в Azure | MSIX, установщики | без секретов в GitHub |
| Ключ minisign релизов приложения (`MINISIGN_RELEASE_KEY`, PKG-018) | Secret окружения `release` (обязательный ревьюер — владелец, развёртывание только с тегов `app-v*`); **пока — секрет репозитория**, см. [выше](#как-есть-сейчас) | `release-app.yml`, задача `sign`, только на теге: `SHA256SUMS.minisig` и манифест `releases.json.minisig` (SITE-004, [update-manifests.md](update-manifests.md)) | BUG-047: без ключа релиз падает, а не выходит неподписанным; `tools/ci/check_signing_secrets.py` в `workflow-lint` роняет PR, если секрет подписи читает задача не из его окружения (`release` или, для TestFlight, `store`). Ключи подписи Android, ключ репозитория пакетов (`PA_PKG_REPO_GPG_KEY`) и cosign пока вне окружения — линт показывает их как notice (решение владельца) |
| Ключ cosign для образов NAS-ОС | Secret окружения `release` (или KMS) | DIST-002 | создаёт владелец; публичный ключ — в `policy.json` образа |
| Ключ бакета загрузок (`R2_ENDPOINT`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, DIST-044) | Secrets окружения `os-release` или файл вне репозиториев | `publish-iso.yml` | Object Read & Write на один бакет, со сроком; кладёт `tools/release/r2-key.py`, см. [os-iso-publishing.md](os-iso-publishing.md) |
| Ключ minisign образов ОС (`OS_ISO_MINISIGN_KEY`, DIST-044) | Secret окружения `os-release` | `publish-iso.yml` | создаёт владелец; открытая половина — `distro/keys/iso.pub` |
| Ключ minisign для `config/` (удалённые конфиги) | офлайн у владельца (рекомендация CORE-014, см. [remote-config.md](remote-config.md)); вариант — Secret отдельного окружения публикации конфигов | владелец: `just core sign-config` | публичный ключ встроен в клиенты (`PRODUCTION_PUBLIC_KEY`, CORE-014) |
| `GITHUB_TOKEN` | выдаётся GitHub на запуск | все workflow | по умолчанию только чтение; права повышаются в конкретном job |

Как заменить ключ и что делать при потере или утечке — [runbooks/keys.md](runbooks/keys.md).

Окружения, Secrets и OIDC-доверие настраивает владелец (REPO-005 и задачи PKG/DIST). Агенты и контрибьюторы секреты не видят и не заводят.

### Клиенты облачных хранилищ (NET-017)

Kinolune — публичный OAuth-клиент: PKCE (S256), только чтение, refresh token — в защищённом хранилище устройства. Redirect — loopback `http://127.0.0.1:47290/` (если порт занят — любой порт `127.0.0.1`, Google и Microsoft это принимают); на Android со своим клиентом можно включить `kinolune://oauth`.

| Провайдер | Где регистрировать | Тип клиента | Redirect URI | Scope |
|---|---|---|---|---|
| Google Drive | Google Cloud Console → APIs & Services → Credentials, включить Drive API | «Desktop app» (Google выдаёт и secret — кладём в `PA_GDRIVE_CLIENT_SECRET`) | loopback (любой порт) | `https://www.googleapis.com/auth/drive.readonly` — «restricted»: без проверки Google приложение видят до 100 тестовых пользователей; для всех — верификация (CASA). Решение владельца |
| OneDrive | Microsoft Entra admin center → App registrations, «Accounts in any organizational directory and personal Microsoft accounts» | «Mobile and desktop applications», public client flows: Yes, **без** client secret | `http://127.0.0.1` (порт Microsoft для loopback не сравнивает) и при желании `kinolune://oauth` | `Files.Read offline_access` |
| Dropbox | dropbox.com/developers → App Console, «Scoped access», «Full Dropbox» | PKCE без app secret | `http://127.0.0.1:47290/` (точное совпадение) | `files.metadata.read files.content.read account_info.read` |
| MEGA | mega.io/developers (ключ приложения SDK) | — | — | вход по e-mail и паролю; ключ `ak` необязателен |

Пользователь может ввести свой client ID в форме «Добавить → облако → Дополнительно» (для Google — и свой secret); он хранится в настройках источника (client ID) и в защищённом хранилище (secret).

## Секреты пользователя на устройстве (`pa-secrets`)

Всё выше — секреты проекта и сборок. Секреты пользователя (пароли SMB/WebDAV, токены Twitch и Trakt, свой ключ TMDB, сессия Last.fm и токен ListenBrainz) живут только на его устройстве, в системном защищённом хранилище, через крейт [`pa-secrets`](../../core/crates/pa-secrets) (CORE-007, исследование 04 §5.1). В настройки (`pa-runtime`, экспортируются в JSON), в SQLite библиотеки и в логи они не попадают.

| Платформа | Хранилище | Как подключено |
|---|---|---|
| macOS | Keychain | `keyring-core` + `apple-native-keyring-store` |
| Windows | Credential Manager (DPAPI) | `keyring-core` + `windows-native-keyring-store` |
| Linux, BSD | Secret Service (GNOME Keyring, KWallet, KeePassXC) | `keyring-core` + `zbus-secret-service-keyring-store` (чистый Rust, без OpenSSL) |
| Android | Android Keystore (AES-256) + AES-GCM, шифртексты в приватном SharedPreferences | `KeystoreSecretStore` ([`clients/android/secrets`](../../clients/android/secrets)); Flutter — плагин [`pa_platform_secrets`](../../clients/flutter/packages/pa_platform_secrets) → `secrets_open_platform` (FRB); Kotlin + UniFFI — `CorePlatformSecretStore` → `secrets_open` |
| iOS, iPadOS | Keychain, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, без iCloud | [`KeychainSecrets.swift`](../../clients/flutter/app/ios/Runner/KeychainSecrets.swift) в раннере: канал `pa_platform_secrets` для ядра, `app.kinolune/secure_store` для приложения |
| tvOS | Keychain, `kSecAttrAccessibleAfterFirstUnlock`, без iCloud | `KeychainSecretStore` в SwiftPM-пакете `PACore` (UniFFI `PlatformSecretStore` → `secretsOpen(platform:)`) |

- **Ключи** — `[A-Za-z0-9._:@-]`, до 128 байт: `source.password:<id источника>`, `twitch.tokens:<user id>`, `trakt.tokens:<id>`, `provider.api_key:tmdb`. Ключ хранится открыто (имя элемента в Keychain), поэтому в нём только внутренние id — без email и логинов.
- **Значения** — до 1280 байт (предел Credential Manager); в памяти `SecretString` обнуляется при освобождении, `Debug` печатает `***`.
- **Порядок выбора** (`pa_secrets::open`, в FFI — `secrets_open`): колбэк платформы → системное хранилище → зашифрованный файл. На мобильных без колбэка — ошибка `Unavailable`, файла нет.
- **Запасной вариант** — только десктоп, когда хранилище ОС не работает (headless Linux, оконный менеджер без Secret Service, Wayland без gnome-keyring, песочницы Flatpak/AppImage, запертая связка ключей, демон, который не отвечает): `secrets.enc` в каталоге данных ядра, ChaCha20-Poly1305 (до BUG-482 — XChaCha20-Poly1305; старый файл переписывается при первом открытии), ключ — HKDF-SHA256 от случайного `secrets.key` (0600) и `/etc/machine-id`. Это защита от случайного чтения, бэкапов и копирования каталога на другую машину, но **не** от программ того же пользователя и не от локального злоумышленника с доступом к файлам. Ядро сообщает `fallback_reason` и `fallback_kind` (`unavailable`, `locked`, `timeout`, `failed`); приложение один раз показывает уведомление, а в «Настройки → Конфиденциальность» всегда пишет, где лежат пароли. Когда хранилище заработает, следующий `open` переносит секреты в него и удаляет файл (если хранилище откажет посреди переноса, файл остаётся и используется). Повреждённый файл откладывается в `secrets.enc.corrupt`, пароли вводятся заново.
- **Сроки ([ADR-0053](../adr/0053-keychain-deadlines-and-fallback.md)).** Хранилище ОС никогда не блокирует надолго: подключение и проверка — не дольше 5 с (`OpenOptions::open_timeout`), каждый вызов — не дольше 10 с (`call_timeout`, иначе `SecretError::Timeout`, в FRB код `timeout`). Пока зависший вызов не вернулся, следующие отказывают сразу. Запертая связка по умолчанию на Linux распознаётся по свойству `Locked` без окна разблокировки и сразу ведёт к файлу: на HTPC и ТВ окно разблокировки никто не увидит. Чтобы пользоваться связкой, разблокируйте её (например, в «Паролях и ключах») и перезапустите приложение.
- **Мобильные (CORE-015, [ADR-0037](../adr/0037-platform-secret-stores.md)).** Android: ключ AES-256 в Keystore без требования аутентификации пользователя (фоновые задачи читают секреты, как `AfterFirstUnlock`), каждое значение — AES-GCM со случайным IV, ключ секрета — associated data; не расшифровывается (ключ Keystore потерян после переноса данных) — запись удаляется и считается отсутствующей. Tink не нужен: он делает то же поверх Keystore и добавляет ~1,5 МБ. Flutter-приложение после открытия библиотеки на Rust-ядре вызывает `openPlatformSecrets(dataDir:)`: ядро (FRB) получает Dart-колбэк, Dart пересылает вызовы по каналу `pa_platform_secrets` в Kotlin; поток ядра ждёт ответ не дольше 30 с. Функции секретов FRB (`secretGet/Set/Delete`, `secretsOpenPlatform`, `secretsOpenDefault`) — не `sync`. `CoreSources.open` берёт уже открытое хранилище.
- **iPhone и iPad: запуск на запертом устройстве (BUG-259).** iOS запускает приложение в фоне (загрузки, push), когда экран заперт, и тот же процесс потом показывает интерфейс. Поэтому секреты читаются после первой разблокировки с включения устройства и не уходят с него: ни в iCloud, ни на другой iPhone из резервной копии. Элементы, которые раньше создал `flutter_secure_storage` (`WhenUnlocked`), меняются на месте, без удаления, когда устройство отперто. Отказ Keychain на iOS — `SecureStoreException`, а не переход на память: чтение повторяется, когда приложение выходит на экран (`SecretLoads`, `AccountController.cameToFront`), о несохранённом говорит интерфейс. Память на время сеанса остаётся только у сборки для симулятора без подписи.
- **Маскирование в логах:** `pa_secrets::redact` (в FFI — `redact_secrets`) заменяет на `***` все значения, прошедшие через хранилище в этом процессе, поля вида `password=`, `"access_token": "…"`, `api_key=`, заголовки `Bearer …`/`Basic …` и пароль в URL (`smb://user:***@host`). Логгер (CORE-008) прогоняет через неё каждую строку.

**Тесты.** `cargo test -p pa-secrets` проверяет выбор бэкенда, запасной файл и перенос из него; `tests/keychain_hang.rs` — что хранилище не блокирует дольше срока: поддельное хранилище, которое не отвечает при подключении, при записи или посреди переноса, запертое и отсутствующее, а на Linux — настоящий клиент Secret Service в дочернем процессе без сессионной шины (`DBUS_SESSION_BUS_ADDRESS` не задан) и с поддельной шиной, которая принимает соединение и молчит. Тест `tests/native.rs` ходит в настоящее хранилище ОС под отдельным именем сервиса и всё за собой удаляет. Он запускается только с `PA_SECRETS_NATIVE_TEST=1` (иначе на машине разработчика запертая связка ключей покажет окно разблокировки и тест зависнет); CI задаёт переменную на macOS и Windows, а на Linux поднимает одноразовый gnome-keyring:

```bash
# Отдельный XDG_DATA_HOME: ваша настоящая связка ключей не трогается.
XDG_DATA_HOME="$(mktemp -d)" dbus-run-session -- sh -c \
  'echo test | gnome-keyring-daemon --unlock --components=secrets >/dev/null; \
   PA_SECRETS_NATIVE_TEST=1 cargo test -p pa-secrets --test native'
```

Платформенные хранилища (CORE-015): instrumented-тесты на эмуляторе — `just android secrets-test-device` (нужны `tools/bindings/build-aar.sh --debug x86_64` и `ANDROID_SERIAL`; запись, чтение, перезапись, удаление, шифрование на диске, привязка к ключу, потерянный ключ Keystore, путь через ядро UniFFI и перезапуск процесса — Android Test Orchestrator запускает каждый шаг в новом процессе). XCTest — только macOS CI (workflow `apple-core.yml`): `KeychainSecretStoreTests` в пакете `PACore` (`tools/bindings/test-pacore.sh ios|tvos`) на симуляторе без приложения-хоста получают `errSecMissingEntitlement` (-34018) и пропускаются с этой причиной; настоящий прогон — `CoreSecretsTests` в tvOS-приложении (`clients/apple/TVApp`, job `tvapp`: тесты с хостом, Keychain доступен), перезапуск процесса — два отдельных запуска `xcodebuild test` шагов `CoreSecretsRestartTests`. tvOS-приложение открывает хранилище при старте (`CoreSecrets.open()`).

`pa_secrets::open` и вызовы хранилища блокируют поток до своего срока (5 и 10 с) — вызывайте их не из UI-потока (функции FRB не `sync`).

## Проверки

- **Локально:** хук gitleaks из [`.pre-commit-config.yaml`](../../.pre-commit-config.yaml) проверяет индексированные изменения перед коммитом и блокирует коммит с ключом. Включается один раз на клон:
  ```bash
  pipx install pre-commit   # или pip install --user pre-commit
  pre-commit install
  ```
  Ручная проверка всего дерева: `pre-commit run --all-files`.
- **CI:** job `gitleaks` в [`hygiene.yml`](../../.github/workflows/hygiene.yml) сканирует все коммиты PR, а на `main` — всю историю. Конфигурация и allowlist — [`.github/gitleaks/gitleaks.toml`](../../.github/gitleaks/gitleaks.toml), разобранные ложные срабатывания — [`.github/gitleaks/.gitleaksignore`](../../.github/gitleaks/.gitleaksignore) (заглушки вида `changeme` разрешены).
- **GitHub:** secret scanning и push protection в настройках репозитория (Settings → Code security) — включает владелец; push protection отклоняет `git push` с ключом известного провайдера ещё до попадания в репозиторий.

Ложное срабатывание: замените значение на заглушку или, если это действительно не секрет (тестовый вектор, публичный ключ), добавьте узкое правило в allowlist `.github/gitleaks/gitleaks.toml` с комментарием в PR. Комментарий `gitleaks:allow` в строке тоже работает, но его увидит ревьюер.

## Если секрет утёк

1. **Сразу отзовите или смените ключ** у провайдера — это главное, история git вторична.
2. Сообщите владельцу приватно (Security → Report a vulnerability, см. [SECURITY.md](../../.github/SECURITY.md)).
3. Замените ключ в Secrets окружения или в `.env.local`.
4. Переписывать историю `main` (`git filter-repo`) имеет смысл только вместе с отзывом ключа и только по решению владельца.
