<!-- SPDX-License-Identifier: MPL-2.0 -->
# distro/updated — `alpha-updated`, агент обновлений NAS-ОС (Go)

Демон проверяет, скачивает и ставит новые образы ОС через штатный `bootc`, умеет откатываться и перезагружает машину только в окне обслуживания, когда никто ничего не смотрит. Архитектура — [исследование 05 §4.1–4.2](../../docs/research/05-nas-linux-distro.md), решения — [ADR-0164](../../docs/adr/0164-alpha-updated-agent.md), фаза 0 — [ADR-0010](../../docs/adr/0010-nas-os-phase0.md).

Стандартный `bootc-fetch-apply-updates.timer` в образе **замаскирован** (вместе с его `.service`): он сам ставит обновление и перезагружает машину посреди фильма. Вместо него работает `alpha-updated`.

## Что делает

| Операция | Команда bootc | Перезагрузка |
|---|---|---|
| проверка | `bootc upgrade --check` (только манифест), затем `bootc status --format=json` → `cachedUpdate` | нет |
| загрузка | `bootc upgrade --download-only`: образ скачан и подготовлен, но **заблокирован** — случайная перезагрузка его не применит | нет |
| применение | `bootc upgrade --from-downloaded` (разблокировать скачанное) или `bootc upgrade`, если не скачано; затем `systemctl reboot` | да |
| смена канала | `bootc switch <репозиторий>:<канал>`; новый деплоймент применится при следующей перезагрузке (в окне или по кнопке) | нет |
| откат | `bootc rollback`; с `reboot: true` — сразу `systemctl reboot` | по запросу |
| статус | `bootc status --format=json` | — |

Одновременно идёт **одна** операция; вторая получает `409 busy`. Пока операция идёт, статус берётся из кэша (bootc может держать блокировку).

### Состояния обновления (`update.state`)

`up-to-date` → `available` (нашли при проверке) → `downloaded` (скачано, заблокировано) → `staged` (разблокировано или новый канал: применится при перезагрузке). Ещё есть `rollback-queued` (откат применится при перезагрузке) и `unknown` (не удалось прочитать `bootc status`, текст ошибки — в `bootc_error`).

Старые версии bootc не пишут поле `downloadOnly`; тогда агент помнит digest скачанного в `state.json`.

### Вышла версия новее, а прежняя ещё ждёт (BUG-380)

bootc пишет найденное при проверке к тому образу, который скачал последним. Пока ничего не скачано, это `status.booted.cachedUpdate`; когда версия 2 скачана и ждёт, версия 3 появляется в `status.staged.cachedUpdate`.

| Что ждёт | Что показывает агент | Что ставит |
|---|---|---|
| версия 2 скачана | `available`, доступна 3; `staged` — 2 | 3: она скачивается вместо 2 |
| версию 2 человек попросил поставить «в окно» | 2 | 2; о версии 3 станет известно после перезапуска. Запрос можно отменить, тогда предлагается 3 |
| версия 2 разблокирована, её поставит любой перезапуск | `staged`, 2 | 2 |
| выпуск версии 2 остановлен | 3 | 3, даже если просили 2 |
| версию 3 скачать не удалось | 2 и ошибка загрузки | 2; загрузка 3 повторяется раз в 30 минут |
| версию 3 убрали из реестра | снова 2 | 2; следующая проверка спросит заново |

Запрос «в окно» помнит digest (`pending_digest` в `state.json`). Если к моменту загрузки в реестре уже другая версия, агент её не ставит: запрос снимается, а в `last_error` написано, что версию нужно выбрать заново.

## Настройки

Хранятся в `/var/lib/alpha/updated/settings.json` (запись атомарная: временный файл, fsync, rename; права 0600).

| Поле | Значения | По умолчанию |
|---|---|---|
| `channel` | `stable`, `beta` | канал, с которого установлено устройство (тег образа), иначе `stable` |
| `auto` | `off` — только проверять и показывать «есть обновление»; `download` — ещё и скачивать в фоне; `install` — скачать и поставить в окне обслуживания. Можно передать `true`/`false` (= `install`/`off`) | `install`; в издании Desktop — `download` (флаг `-default-auto`, DIST-042): человек сидит за самой машиной |
| `window` | `"HH:MM-HH:MM"` по местному времени устройства, может переходить через полночь (`"23:30-01:00"`), конец не включается | `"03:00-05:00"` |

В `state.json` рядом — время последней проверки, запрос «поставить в окно», последняя ошибка и запись о последнем применении (`pending` → `booted` или `not-booted`, если после перезагрузки загрузилась старая версия: откат greenboot или выбор в меню загрузки).

## Планировщик

Шаг раз в минуту (первый — через 2 минуты после старта):

1. Проверка раз в 6 часов (`-check-interval`); после ошибки — повтор не раньше чем через 30 минут.
2. Если есть обновление и `auto` ≠ `off` (или пользователь попросил «поставить в окно») — скачать (`--download-only`). Ошибка загрузки повторяется не чаще раза в 30 минут.
3. Если скачано и (`auto` = `install` или есть запрос «в окно») и сейчас окно обслуживания — спросить медиасервер. Если он занят или не ответил — отложить до следующего шага (в журнал пишется не чаще раза в 15 минут). Иначе — разблокировать, **ещё раз** спросить медиасервер прямо перед перезагрузкой и перезагрузиться.

Явные действия пользователя («Обновить сейчас», «Откатить и перезагрузить») вето медиасервера **не** проверяют: это решение человека, предупреждать о просмотре должен интерфейс.

## Поэтапная раскатка (DIST-012)

Сам агент ставит только то, что выпущено подписанным манифестом канала, и только на свою долю устройств. Манифест `<канал>.json` с подписью minisign `<канал>.json.minisig` лежит на Pages: `…/updates/os/<канал>.json` (флаг `-channels-url`, переменная `ALPHA_CHANNELS_URL`, `{channel}` заменяется каналом).

```json
{"version": 1, "channel": "stable", "digest": "sha256:…", "os_version": "45.20261218.1",
 "percent": 25, "halt": false, "issued_at": "2026-12-18T10:00:00Z", "note": "…"}
```

- **Когорта устройства** — `sha256(machine-id, digest) mod 100`. Устройство получает обновление, когда его когорта меньше `percent`. У каждого релиза свой набор ранних устройств, а внутри релиза место устройства постоянно, поэтому расширение 5 → 25 → 100 только добавляет устройства.
- **Переход по digest.** Ставится только `digest` из манифеста. Если тег в реестре ушёл дальше манифеста, обновление ждёт (`not-released`).
- **`halt`** — стоп-кран: выпуск не ставит никто, ни сам агент, ни кнопка «Обновить сейчас» (`409 halted`). Скачанное, но не установленное остаётся заблокированным до снятия стоп-крана.
- **Запрос пользователя** «поставить в окно» не ждёт своей когорты, но стоп-кран действует и на него.
- **Нет манифеста** (сеть, подпись, чужой канал, манифест старше уже виденного): сам агент ничего не ставит, «Обновить сейчас» работает.
- Последнее решение видно в `GET /v1/status` → `update.rollout` (`allowed`, `reason`: `cohort`, `not-released`, `halted`, `no-manifest`; когорта, процент, заметка).
- Окно обслуживания и вето медиасервера (ниже) действуют как раньше.

Подпись: minisign, ключи в `/usr/share/alpha/keys/channels.pub` (флаг `-channels-key`; несколько ключей — по строке). Проверка — свой код на стандартной библиотеке Go (`internal/rollout`: Ed25519 и BLAKE2b-512 по RFC 7693), подписи и «ED», и «Ed». **Без файла ключа раскатка выключена** и агент ставит всё, что найдёт, как до DIST-012. Ключ кладётся в `distro/keys/channels.pub`, и образ берёт его оттуда.

Выпуск: `distro/scripts/channel-manifest.sh <канал> <digest> <версия> <процент> [заметка]` или `<канал> --halt [заметка]` пишет и подписывает `config/os-channels/<канал>.json`. После коммита `tools/release/pages_manifests.sh` проверяет подпись и кладёт пару на Pages.

## Обновление с экрана устройства (DIST-036)

Человек перед экраном (Kinolune-сессия, рабочий стол, ТВ) обновляет систему кнопкой, **без пароля**. Для этого у агента второй сокет, `/run/alpha-updated/session.sock` (`alpha-updated-session.socket`, `FileDescriptorName=session`, `root:kinolune 0660`).

- **Что можно:** `GET /v1/status`, проверка, загрузка, установка («сейчас» или «в окно»), отмена и откат.
- **Чего нельзя:** настроек (канал, авто, окно) на этом сокете нет — это остаётся админке со входом.
- **Как проверяется доступ:** каждое изменение агент проверяет в polkit — `pkcheck --action-id org.kinolune.os-update.manage --process <pid>,<start>,<uid>`, где pid и uid берутся из `SO_PEERCRED`.
- **Кому разрешено:** правило `50-kinolune-os-update.rules` даёт действие только активной локальной сессии участника группы `kinolune`; не по SSH и не сессии в фоне. По умолчанию у действия `no`, поэтому пароль не спрашивается никогда.
- **Root:** polkit разрешает root всё. Это не лазейка: root и так может запустить `bootc` напрямую.
- **Отказ:** ответ `403 forbidden`.

Заметки к выпуску и размер берутся из манифеста канала (`notes` по языкам, `size` в байтах) и попадают в `update.rollout.notes` и `update.rollout.size`. Заполняются так: `NOTES_DIR=… SIZE=… distro/scripts/channel-manifest.sh …`.

В приложении есть уведомление в правом верхнем углу (4 с), значок на Главной и меню «Обновить»: что нового, размер, загрузка, затем «Перезагрузить сейчас» или «Позже». Код — `clients/flutter/app/lib/os_update/`.

## Вето медиасервера

Интерфейс в коде — `agent.Vetoer` (`Busy(ctx) (busy, reason, err)`), реализация — `agent.HTTPVeto`, несколько источников объединяет `agent.MultiVeto`.

Медиасервер отдаёт этот адрес с SRV-019. Он отвечает только самой машине (loopback), на запросы с других адресов возвращает 403. Сессии на паузе тоже считаются занятостью.

```http
GET https://127.0.0.1:8487/api/v1/system/activity
200 OK
{"busy": false, "sessions": 0, "reason": ""}
```

Настройки:

- `ALPHA_MEDIA_ACTIVITY_URL` (`-media-activity-url`) — адрес, по умолчанию `https://127.0.0.1:8487/api/v1/system/activity`; пустое значение выключает вето;
- `ALPHA_MEDIA_TLS_CERT` (`-media-cert`) — сертификат сервера, по умолчанию `/var/lib/alpha-media/tls/server.crt`. Это каталог данных сервера (`StateDirectory=alpha-media`), где он при первом старте создаёт самоподписанный сертификат (SRV-004). Если в конфиге сервера задан свой `[tls] cert`, этот путь нужно поменять.

**Как проверяется сервер.** Сервер работает по HTTPS с самоподписанным сертификатом. Поэтому системные CA не используются, а сертификат **пиннится**. При каждом запросе агент читает файл сертификата (PEM или DER) и считает SHA-256 DER-сертификата. Сервер с другим сертификатом не принимается. Это тот же отпечаток `sha256:…`, что пиннят клиенты (TOFU). `InsecureSkipVerify` включён только вместе с этой проверкой: она заменяет проверку цепочки и имени.

Как читается ответ:

| Ситуация | Решение |
|---|---|
| `busy: true` или `sessions > 0` | занят — перезагружать нельзя; `reason` попадает в журнал и в админку |
| нет файла сертификата | сервер не установлен или ни разу не запускался. Агент пробует plain HTTP на том же адресе (сервер с `[tls] enabled = false`); если и там нет ответа — «не занят» |
| соединение отклонено (сервер остановлен) или `404` (сервер без этого адреса) | «не занят» — без сервера ничего не играет |
| сервер отвечает не TLS (на ClientHello пришёл HTTP 400 — TLS выключили, а старый сертификат остался) | повтор по plain HTTP на том же адресе |
| **отпечаток не совпал** | ошибка, перезагрузка откладывается. В журнал пишется `media server certificate pin mismatch` с ожидаемым отпечатком |
| другая ошибка TLS, тайм-аут (5 с), другой код ответа, неверный JSON | «не знаю» — перезагрузка откладывается |

Plain HTTP — только запасной путь для сервера без TLS: его определяют по отсутствию сертификата или по HTTP-ответу на TLS-рукопожатие. URL с `http://` в настройке выключает TLS и пиннинг совсем.

## Вето машины, за которой сидят (DIST-042)

В издании Desktop медиасервера нет, вместо него — `-local-session-veto` (`agent.LocalSessionVeto`). Установка «ночью» ждёт, пока на звуковой карте идёт воспроизведение (`/proc/asound/…/status` в состоянии `RUNNING`: фильм, музыка, звонок) или открыт рабочий стол (`plasmashell`), где может быть несохранённая работа. Режим ТВ без звука перезагрузку не держит. На паузе звук не идёт, поэтому фильм на паузе вето не ставит.

## API (unix-сокет)

Сокет `/run/alpha-updated/api.sock`, его создаёт `alpha-updated.socket`: владелец `root:alpha-admin`, права `0660`. Подключаться могут только root и члены группы `alpha-admin` (её получает `alpha-admin.service` через `SupplementaryGroups=`, группа задана в `/usr/lib/sysusers.d/alpha.conf`). Наружу API не открыт: веб-админка (DIST-013) проксирует его как `/api/system/update…` (05 §4.1). Каждый изменяющий запрос пишется в журнал с uid, gid и pid клиента (`SO_PEERCRED`).

| Метод и путь | Тело | Ответ |
|---|---|---|
| `GET /healthz` | — | `200 {"service":"alpha-updated","status":"ok"}` |
| `GET /v1/status` | — | полный статус: `booted`, `staged`, `rollback`, `tracking`, `update`, `settings`, `last_apply`, `next_window`, `bootc_error` |
| `GET /v1/update` | — | `update`: `state`, `current_version`, `available`, `pending_apply`, `last_check`, `operation`, `last_error` |
| `POST /v1/update/check` | — | `202 {"operation":…}` |
| `POST /v1/update/download` | — | `202` |
| `POST /v1/update/apply` | `{"when":"now"}` (по умолчанию) или `{"when":"maintenance"}` | `202 {"operation":…}` или `202 {"pending_apply":true}` |
| `DELETE /v1/update/apply` | — | отменить «в окно»: `200 {"pending_apply":false}` |
| `POST /v1/rollback` | `{"reboot": true}` | `202` |
| `GET /v1/settings` | — | настройки |
| `PUT /v1/settings` | любое подмножество `{"channel","auto","window"}` | `200 {"settings":…, "operation": …}` (операция `switch`, если сменился канал) |

Ошибки: `400 bad_request` (неверный JSON, лишние поля, неверные значения), `409 busy` (идёт другая операция), `409 conflict` (нечего ставить, некуда откатываться). Результат фоновой операции — в `update.operation` (пока идёт) и `update.last_error`.

```bash
S=/run/alpha-updated/api.sock
curl -s --unix-socket $S http://localhost/v1/status | jq
curl -s --unix-socket $S -X POST http://localhost/v1/update/check
curl -s --unix-socket $S -X PUT -d '{"auto":"download","window":"02:00-04:00"}' http://localhost/v1/settings
curl -s --unix-socket $S -X POST -d '{"when":"maintenance"}' http://localhost/v1/update/apply
```

## Снапшоты `/var` (DIST-010)

bootc не откатывает `/var`, поэтому перед каждой перезагрузкой в обновление агент делает read-only снапшот сабволюма `@var`. Если обновление не удержалось, `/var` возвращается к этому снапшоту ещё до монтирования. Решение — [ADR-0174](../../docs/adr/0174-var-snapshots.md).

- **Перед перезагрузкой** (после вето): `btrfs subvolume snapshot -r @var @var-snapshots/<UTC>` и маркер `@var-snapshots/pending.json` (checksum старого и нового деплоймента). Снапшот не удался — перезагрузки нет, ошибка видна в `update.last_error`. Хранятся 3 последних снапшота.
- **При каждой загрузке** `alpha-var-restore.service` (до `var.mount`) запускает `alpha-updated var-restore`:
  - загрузилась новая версия → в маркере отмечается `to_booted`;
  - снова старая, а новая уже работала (greenboot откатил) → `@var` уходит в `@var-snapshots/<UTC>-replaced` (read-only, данные не теряются), новый `@var` создаётся из снапшота, итог пишется в `last-restore.json`;
  - новая так и не загрузилась → маркер удаляется.
- **Подтверждение:** когда новая версия достигла `boot-complete.target` (прошли проверки greenboot), агент удаляет маркер. После этого ручной откат ОС `/var` не трогает: базу открывает старая версия (expand→contract, LIB-002).
- Верхний уровень btrfs монтируется во `/run/alpha-varsnap` только на время операции. Устройство берётся из `/sysroot`, сабволюм — из строки `/var` в `/etc/fstab`. Без разметки `@var` (dev-диск) обновление идёт без снапшота, с предупреждением в журнале.
- В статусе: `var_snapshots.{snapshots,pending,last_restore}` и `last_apply.var_snapshot`.

Посмотреть вручную:

```bash
dev=$(findmnt -no SOURCE /sysroot | sed 's/\[.*//'); mkdir -p /run/t && mount -o subvolid=5 "$dev" /run/t
ls /run/t/@var-snapshots; cat /run/t/@var-snapshots/*.json; umount /run/t
journalctl -b -u alpha-var-restore
```

## Журнал

Структурированный JSON (`log/slog`) в stderr → journald: `journalctl -u alpha-updated -o cat | jq`. Поля: `msg`, `op`, `auto`, `duration`, `digest`, `version`, `err`, для API — `method`, `path`, `uid`, `gid`, `pid`. Уровень — `-log-level`.

## Файлы и юниты

| Путь | Что |
|---|---|
| `/usr/libexec/alpha/alpha-updated` | статический бинарник (собирается в стадии `go-build` образа из этой папки) |
| `/usr/lib/systemd/system/alpha-updated.{service,socket}` | демон и его сокет; оба включены preset-ом |
| `/usr/lib/sysusers.d/alpha.conf` | группа `alpha-admin` |
| `/var/lib/alpha/updated/` | `settings.json`, `state.json` (`StateDirectory=`, 0700) |
| `/usr/lib/systemd/system/alpha-var-restore.service` | ранний откат `/var` к снапшоту (`alpha-updated var-restore`), включён preset-ом |
| `@var-snapshots/` (верхний уровень корневого btrfs) | снапшоты `@var`, `pending.json`, `last-restore.json` |

Флаги: `-socket`, `-socket-group` (если запускать без systemd), `-state-dir`, `-bootc`, `-version-file`, `-media-activity-url`, `-media-cert`, `-local-session-veto`, `-default-auto`, `-reboot-command`, `-check-interval`, `-tick`, `-start-delay`, `-log-level`, `-var-snapshots` (по умолчанию `true`), `-var-keep` (по умолчанию 3). Подкоманда `var-restore` — ранний шаг загрузки (см. выше).

## Разработка и тесты

```bash
cd distro/updated
gofmt -l . ; go vet ./... && go test -race ./...     # или: just distro::updated-test
```

Только стандартная библиотека Go, внешних модулей нет. Тесты не трогают настоящий bootc:

- `internal/fakebootc` — bootc в памяти: реестр, booted/staged/rollback, `--download-only` с блокировкой, перезагрузка, откат greenboot, ошибки по команде; `bootc status` отдаётся в настоящем JSON-формате;
- `internal/bootc` — разбор `bootc status --format=json` (пример в `testdata/`), аргументы команд, запуск настоящего процесса на shell-скрипте вместо bootc;
- `internal/agent` — проверка, загрузка, применение, откат, более новая версия при уже скачанной (`newer_test.go`), ошибки, «одна операция», смена канала, сохранение настроек и состояния, окно обслуживания, вето во время просмотра;
- `internal/api` — все маршруты через настоящий unix-сокет, коды ошибок, журнал с uid клиента;
- `internal/varsnap` — снапшот, маркер, откат при загрузке, хранение трёх, отказы (btrfs эмулируется каталогами), разбор fstab, mountinfo и `ostree=`;
- `internal/settings` — окна (в том числе через полночь), проверка значений, атомарная запись.

## Обновления из приложения (DIST-035)

Медиасервер на той же машине отдаёт администраторам семьи состояние агента и передаёт ему только известные действия: `GET/POST/PUT /api/v1/system/update` (`server/src/os_update.rs`). Доступ к сокету — группа `alpha-admin` в `alpha-media.service`. Путь к сокету меняется настройкой `[updates] os_agent` или `ALPHA_MEDIA_OS_UPDATE_SOCKET`. Сокета нет — сервер отвечает 404, и приложение не показывает раздел. «Установить сейчас» из приложения не спрашивает вето: человек видит, сколько устройств смотрит, и решает сам.

## Ручная проверка на VM

Пока не выполнена (см. PR DIST-009). Чек-лист — образ из этой ветки, VM из `distro/tests/vm-switch-rollback.sh` (`KEEP=1`), локальный реестр с v1 и v2:

1. `systemctl status alpha-updated.socket alpha-updated` — оба активны; `stat -c '%a %U %G' /run/alpha-updated/api.sock` → `660 root alpha-admin`; `systemctl is-enabled bootc-fetch-apply-updates.timer` → `masked`.
2. От обычного пользователя `curl --unix-socket …/healthz` — `Permission denied`; от root — `ok`.
3. Опубликовать v2, `POST /v1/update/check` → `available`; `POST /v1/update/download` → `downloaded`, `bootc status` показывает download-only. `systemctl reboot` — загрузилась **v1** (скачанное не применилось).
4. `POST /v1/update/apply {"when":"now"}` — перезагрузка в v2, `last_apply.result` = `booted`.
5. `POST /v1/rollback {"reboot":true}` — снова v1.
6. Окно: `PUT /v1/settings {"window":"<сейчас>-<через 10 мин>"}`, перезапустить сервис с `-start-delay=10s`; при заглушке медиасервера (404) — перезагрузка в окне. С медиасервером SRV-019 во время воспроизведения (или на паузе) перезагрузки нет, в журнале «update postponed». Подменить `/var/lib/alpha-media/tls/server.crt` чужим сертификатом — в журнале `pin mismatch`, перезагрузки нет.
7. `PUT /v1/settings {"channel":"beta"}` при опубликованном теге `:beta` — `bootc status` показывает staged с `:beta`.
8. `journalctl -u alpha-updated -o cat` — JSON-строки с `op`, `uid`.
