<!-- SPDX-License-Identifier: MPL-2.0 -->
# Ключи Apple: что сделать владельцу (PKG-008, PKG-012)

Код готов, не хватает только ключей. Пока их нет, всё работает как раньше: приложение для Mac выходит с подписью ad-hoc и подсказкой, как его открыть, а TestFlight выключен.

| Что | Workflow | Окружение GitHub | Когда |
|---|---|---|---|
| Kinolune для Mac: подпись Developer ID, нотаризация, DMG без предупреждений | `release-app.yml` | `release` | сам, на теге `app-v*` |
| iPhone, iPad и Apple TV в TestFlight | `testflight.yml` | `store` | только вручную |

**Быстрый путь.** Шаги 3, 4 и сертификат с ключом из шагов 7 и 8 делает одна команда, без «Связки ключей» и паролей:

```bash
bash tools/release/apple_owner_keys.sh
```

Она сама открывает страницы Apple и говорит, что нажать. Скачанный файл находит в «Загрузках», проверяет и кладёт в секреты GitHub. Прервать можно в любой момент: при новом запуске готовое пропускается. Останутся пять профилей (шаг 7, пункт 2).

Части независимы: можно сначала сделать Mac (шаги 1–4), а TestFlight потом (шаги 5–8).

Ключи и пароли не присылайте в чат и не кладите в репозиторий. Команды ниже выполняйте сами на своём Mac.

## Mac

### 1. Аккаунт Apple

Вступите в Apple Developer Program на [developer.apple.com/programs](https://developer.apple.com/programs/) (99 $ в год). Обычно Apple подтверждает аккаунт за день-два.

### 2. Защита окружения `release` — до ключей

GitHub → репозиторий → Settings → Environments → `release`:

- **Required reviewers** — добавьте себя;
- **Deployment branches and tags** → Selected → тег `app-v*` и ветка `main`: из `main` через это же окружение продвигаются версии Kinolune OS (`distro.yml`, задача `promote`).

Без первого пункта релиз с ключами Apple остановится с понятной ошибкой: иначе ключи мог бы взять любой workflow в репозитории.

### 3. Сертификат и ключ нотаризации

1. **Сертификат «Developer ID Application».** Xcode → Settings → Accounts → ваша команда → Manage Certificates → «+» → Developer ID Application. Создать его может только владелец аккаунта (Account Holder).
2. Откройте «Связку ключей», раздел «Мои сертификаты». Правый клик по «Developer ID Application: …» → «Экспортировать» → формат `.p12`, придумайте пароль. Под сертификатом должен быть закрытый ключ: без него файл бесполезен.
3. **Ключ API.** [App Store Connect](https://appstoreconnect.apple.com/) → «Пользователи и доступ» → «Интеграции» → App Store Connect API → ключи команды → «+». Имя `kinolune-notary`, роль **Developer**. Скачайте `.p8` (дают один раз), запишите Key ID и Issuer ID.

### 4. Пять секретов

В Терминале, в папке с файлами. `gh` спросит значение сам, на экране его не видно:

```bash
base64 -i developer-id.p12 | gh secret set APPLE_DEVELOPER_ID_P12 --env release --repo DenisHumen/kinolune
gh secret set APPLE_DEVELOPER_ID_P12_PASSWORD --env release --repo DenisHumen/kinolune
gh secret set APPLE_NOTARY_KEY --env release --repo DenisHumen/kinolune < AuthKey_XXXXXXXXXX.p8
gh secret set APPLE_NOTARY_KEY_ID --env release --repo DenisHumen/kinolune
gh secret set APPLE_NOTARY_ISSUER_ID --env release --repo DenisHumen/kinolune
```

Готово. Следующий тег `app-v*` выйдет подписанным. По ходу релиза GitHub трижды попросит подтверждение (Review deployments): проверка ключей, подпись Mac, подпись контрольных сумм. Файлы `.p12` и `.p8` храните в менеджере паролей, с диска удалите.

После первого подписанного релиза: пройти [проверку на Mac](../checks/macos/PKG-008.md) и убрать обход Gatekeeper из инструкций [по-русски](../user/ru/01-install.md) и [по-английски](../user/en/01-install.md).

## TestFlight

### 5. Окружение `store`

Settings → Environments → New environment → `store`. Те же **Required reviewers** — вы; **Deployment branches** → Selected → ветка `main`. Пока окружения нет, `testflight.yml` просто завершается с заметкой «выключен».

### 6. Идентификаторы и приложения

На [developer.apple.com/account](https://developer.apple.com/account) → Identifiers:

| Идентификатор | Что это | Возможности |
|---|---|---|
| `group.app.kinolune.tv` (App Group) | общая папка приложения и верхней полки Apple TV | — |
| `group.app.kinolune` (App Group) | общая папка приложения и виджета iPhone | — |
| `app.kinolune` | приложение для iPhone и iPad | App Groups → `group.app.kinolune`; Sign in with Apple (как основной App ID); Push Notifications |
| `app.kinolune.RemoteActivity` | пульт на экране блокировки и виджет «Продолжить просмотр» | App Groups → `group.app.kinolune` |
| `app.kinolune.PushText` | настоящий текст уведомления, пока приложение закрыто | App Groups → `group.app.kinolune` |
| `app.kinolune.tv` | приложение для Apple TV | App Groups → `group.app.kinolune.tv` |
| `app.kinolune.tv.topshelf` | верхняя полка Apple TV | App Groups → `group.app.kinolune.tv` |

В App Store Connect → «Приложения» создайте два: iOS с `app.kinolune` и tvOS с `app.kinolune.tv`.

### 7. Сертификат, профили, ключ

1. Сертификат **Apple Distribution** — как в шаге 3, экспорт в `.p12` с паролем.
2. Profiles → «+» → Distribution → **App Store Connect** (для Apple TV — tvOS App Store Connect). Нужны пять, по одному на каждый идентификатор `app.…` из таблицы, все с этим сертификатом. Создавайте после шага 6: профиль запоминает возможности на момент создания.
3. Ещё один ключ API: имя `kinolune-testflight`, роль **Developer**. Если Apple откажет в загрузке, нужна роль App Manager.

### 8. Секреты и запуск

```bash
R="--env store --repo DenisHumen/kinolune"
base64 -i distribution.p12 | gh secret set APPLE_DISTRIBUTION_P12 ${=R}
gh secret set APPLE_DISTRIBUTION_P12_PASSWORD ${=R}
gh secret set APP_STORE_CONNECT_KEY ${=R} < AuthKey_YYYYYYYYYY.p8
gh secret set APP_STORE_CONNECT_KEY_ID ${=R}
gh secret set APP_STORE_CONNECT_ISSUER_ID ${=R}
base64 -i ios-app.mobileprovision | gh secret set APPLE_PROFILE_IOS_APP ${=R}
base64 -i ios-remote-activity.mobileprovision | gh secret set APPLE_PROFILE_IOS_REMOTE_ACTIVITY ${=R}
base64 -i ios-push-text.mobileprovision | gh secret set APPLE_PROFILE_IOS_PUSH_TEXT ${=R}
base64 -i tvos-app.mobileprovision | gh secret set APPLE_PROFILE_TVOS_APP ${=R}
base64 -i tvos-topshelf.mobileprovision | gh secret set APPLE_PROFILE_TVOS_TOPSHELF ${=R}
```

Запуск: GitHub → Actions → TestFlight → Run workflow, ветка `main`, `all`, `ios` или `tvos`. Для одной платформы профили другой не нужны. Подтверждение попросят дважды: перед проверкой ключей и перед загрузкой. Потом сборка появится в App Store Connect → TestFlight, там же добавляются тестировщики. При первой сборке Apple спросит про шифрование — ответ готовится в PKG-013.

Отдельно подайте заявки на multicast networking и CarPlay audio (PKG-012): это формы Apple, код за вас их не отправит.

## Если что-то не так

| Сообщение | Что делать |
|---|---|
| `only a part of the Apple secrets is set, missing: …` | добавить названные секреты или удалить всю группу |
| `the GitHub environment '…' holds Apple secrets but asks nobody for approval` | шаг 2 или 5: Required reviewers |
| `the .p12 does not open` | неверный пароль или в файле нет закрытого ключа |
| `no valid '…' certificate` | не тот тип, истёк или нет промежуточного сертификата Apple. В последнем случае выделите в «Связке ключей» вместе свой сертификат и «Developer ID Certification Authority» (для TestFlight — «Apple Worldwide Developer Relations») и экспортируйте оба в один `.p12` |
| `provisioning profile …: expired`, `another team`, `without the App Group` | создать профиль заново (шаг 7) |
| `provisioning profile …: without Sign in with Apple` | включить эту возможность у `app.kinolune` (шаг 6), потом создать профиль заново (шаг 7) |
| `Apple's notary service answered 'Invalid'` | ниже в журнале список файлов и причин от Apple; это к разработчику |
| Служба Apple не ответила | Actions → Re-run failed jobs: сборка не повторяется |

Вернуться к релизам без подписи — удалить пять секретов из `release`. Developer ID действует 5 лет, Apple Distribution и профили — год: поставьте напоминание. Утёк ключ — сразу отзовите его у Apple, потом [secrets.md](secrets.md).

## Для разработчика

- Решения и их причины — [ADR-NNNN](../adr/NNNN-apple-signing-in-its-own-job.md).
- Что решает, подписывать ли, чем и в каком порядке, — `tools/release/apple_signing.py`; тесты без аккаунта Apple — `python3 -B -m unittest tools/release/test_apple_signing.py` (в CI — `workflow-lint.yml`).
- Новое расширение iOS или tvOS: строка в `STORE_CODE`, секрет профиля в `testflight.yml` и `check_signing_secrets.py`, строка здесь. Иначе сборка остановится. Расширение для Mac: файл прав в `packaging/app/macos/entitlements/`.
- **Часы (EXT-002)** встают в задачу `ios` на место с меткой `EXT-002`: готовое `WatchApp.app` кладётся в `Runner.app/Watch` до проверки состава, в `STORE_CODE` добавляется `app.kinolune.watchkitapp`, в секреты — `APPLE_PROFILE_WATCH_APP`.
- Версия — из `.github/release-please-manifest.json` без `-alpha.N`, номер сборки — `<запуск>.<попытка>` workflow `TestFlight`.
- Mac в TestFlight пока нельзя: нужен App Sandbox (ADR-0089).
- Homebrew: каждый подписанный релиз кладёт заполненный `homebrew/kinolune.rb` в артефакт `release-<версия>`. Публиковать — только по решению владельца: свой tap или `homebrew/cask`.
