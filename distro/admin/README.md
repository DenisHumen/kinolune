<!-- SPDX-License-Identifier: MPL-2.0 -->
# distro/admin — `alpha-admin`, бэкенд админки NAS-ОС (Go)

Один REST/JSON API для веб-админки (DIST-014) и вкладки «Сервер» в клиентском приложении: вход пользователями ОС, состояние и действия над системой через её штатные D-Bus API (systemd, NetworkManager, firewalld, UDisks2, logind), прокси к агенту обновлений `alpha-updated`. Исследование — [05 §5.1](../../docs/research/05-nas-linux-distro.md), решения — [ADR-0165](../../docs/adr/0165-alpha-admin-backend.md), фаза 0 — [ADR-0010](../../docs/adr/0010-nas-os-phase0.md).

API описан в [`internal/server/openapi.yaml`](internal/server/openapi.yaml); работающий сервис отдаёт его по `GET /api/v1/openapi.yaml`.

## Как устроено

```
браузер / приложение ──HTTPS :443 (только LAN)──► alpha-admin (пользователь alpha-admin, без root)
                                                   │  ├─ D-Bus (system bus) ─► systemd, NetworkManager, firewalld, UDisks2, logind
                                                   │  │     изменения разрешает polkit-правило 50-alpha-admin.rules
                                                   │  ├─ journalctl (группа systemd-journal) ─► журнал наших сервисов
                                                   │  ├─ unix /run/alpha-updated/api.sock (группа alpha-admin) ─► alpha-updated
                                                   │  ├─ unix /run/alpha-admin/auth.sock (0600, только alpha-admin)
                                                   │  │         └─► alpha-admin-auth@.service (root, PAM, один процесс на проверку)
                                                   │  ├─ unix /run/alpha-admin/priv.sock (0600, только alpha-admin)
                                                   │  │         └─► alpha-admin-priv@.service (root: пользователи, Samba, SSH)
                                                   │  ├─ unix /run/alpha-admin/storage.sock ─► alpha-admin-storage@.service (root, диски, без сети: пулы, версии файлов)
                                                   │  ├─ unix /run/alpha-admin/files.sock ─► alpha-admin-files@.service (становится самим человеком: его файлы)
                                                   │  └─ unix /run/alpha-admin/backup.sock ─► alpha-admin-backup@.service (root, сеть, без доступа к дискам: резервные копии)
                     HTTP :80 ─► 301 на HTTPS, /health для проверок
```

- **Демон без root.** `alpha-admin.service` работает от системного пользователя `alpha-admin` с жёсткой песочницей (`ProtectSystem=strict`, `NoNewPrivileges`, фильтр системных вызовов, только `CAP_NET_BIND_SERVICE`). Всё, что меняет систему, — вызовы D-Bus, которые polkit разрешает **только этому пользователю и только нужные действия** (перезапуск наших сервисов, переключение подключений и Wi-Fi, открытие наших портов, монтирование, перезагрузка и выключение). Кто может войти, решает сам демон: только администраторы.
- **Пароли проверяет отдельный помощник.** `alpha-admin-auth` запускается systemd на каждое подключение к `/run/alpha-admin/auth.sock` (`Accept=yes`), проверяет один пароль через PAM (сервис `/etc/pam.d/alpha-admin`: `password-auth`, плюс проверки учётной записи — заблокированные и просроченные не войдут) и завершается. Сокет принадлежит `alpha-admin` с правами 0600, помощник дополнительно сверяет `SO_PEERCRED`. Помощник не говорит, почему вход не удался: неизвестный пользователь, неверный пароль, заблокированная и системная учётная запись выглядят одинаково.
- **Фильмы — с тем же входом** (DIST-048, ADR «Один вход для системы и медиатеки»). `/api/v1/media/…` ведёт к медиасерверу через его сокет `/run/alpha-media/door.sock`, который слушает только учётную запись `alpha-admin`; имя вошедшего администратора подставляет сам сервис. Пересылается закрытый список путей (`internal/mediaproxy`): без входа, ключей и самих фильмов. Список людей системы медиасервер получает отсюда же: при старте, раз в 5 минут и после каждого изменения. Приложения входят на медиасервер паролем системы; его проверяет второй экземпляр помощника, `alpha-media-auth@.service`, который слушает только `alpha-media`.
- **Библиотека переезжает на другой пул** (DIST-048, `/api/v1/library-move`, `internal/privhelper/librarymove.go`). Помощник хранилищ копирует файлы в фоне, фильмы всё это время можно смотреть. Потом сервис называет медиасерверу новую папку: записи о файлах остаются те же, поэтому заново ничего не распознаётся и места просмотра целы. Старый файл стирается, только если новый такой же. Новое в старой папке переезжает следом, а файл, который изменили в обоих местах, остаётся (`left`). После выключения питания перенос продолжается. Перенос один за раз; пул нельзя отключить, пока он идёт. Из медиа-архива (DIST-023) библиотека так не переезжает.
- **Пользователи, Samba и SSH — через второй помощник** (DIST-018, ADR-0176). У них нет D-Bus API с polkit, поэтому `alpha-admin-priv` (root, тоже по подключению к `/run/alpha-admin/priv.sock`, 0600, `SO_PEERCRED`) выполняет только фиксированные операции из `internal/privhelper`: список пользователей; создать, сменить пароль, сделать администратором, удалить; синхронизировать пароль Samba; прочитать и записать настройки общих папок; включить и выключить SSH. Команд, путей и текста конфига он не принимает: `smb.conf.d/kinolune.conf` рендерит сам из булевых настроек (`internal/samba`), команды запускает без shell, пароли передаёт только через stdin. Изменения пользователей требуют **пароль действующего администратора** в запросе (`admin_password`, как `sudo`): помощник сам проверяет его через PAM и членство в `wheel`/`alpha-admin`; неверный пароль считается в блокировке входа. Нельзя удалить себя, снять права с себя и с последнего администратора.
- **Системой управляют только администраторы** (решение мейнтейнера): войти могут члены групп `wheel` или `alpha-admin` (05 §5.2: админ = wheel). Остальные пользователи с верным паролем получают `403 not_admin` «Нет прав администратора» — без сессии и без счёта в блокировке. `root` и системные учётные записи (UID < 1000) не входят никогда. Исключение — файлы в браузере (DIST-049): вход с `"files": true` пускает любого пользователя NAS с ролью `user`, и ему открыты только свои файлы (`/api/v1/files…`), всё остальное отвечает 403.

## Веб-интерфейс

`/` отдаёт веб-админку (DIST-014, [ADR-0176](../../docs/adr/0176-admin-web-ui.md)): статические HTML, CSS и ES-модули из [`internal/webui/static`](internal/webui/static), встроенные в бинарник (`go:embed`), без сборки и CDN, под строгий CSP `default-src 'self'`. Страницы: вход, обзор, обновления (проверить, скачать, установить сейчас или в окне, откатить, канал и авто-режим), сеть и доступ из LAN, пользователи, общие папки и SSH (если API их перечисляет, DIST-018), диски, службы и питание, «Расширенный режим (Cockpit)». Данные — только из этого же API. Цвета — семантические токены `tokens.css` (копия `design/tokens/generated/web/tokens.css`, палитра `bordeaux-graphite`); строки — общий с терминалом модуль [`distro/i18n`](../i18n) (адрес для браузера — `/static/i18n/{ru,en,uk}.json`). После `just design tokens` скопируйте `tokens.css` заново — иначе упадёт `TestTokensUpToDate`.

## Файлы в браузере

DIST-049, решение — [ADR-NNNN](../../docs/adr/NNNN-files-in-the-browser.md), код — `internal/files`.

- **Кто работает с файлами.** Не демон. На каждый запрос systemd запускает `alpha-admin-files`: он проверяет билет входа, берёт место из тех же настроек, что у Samba, становится этим человеком (`setresuid`) и только потом открывает файл. Права решает ядро, как у любой программы этого человека.
- **Билет.** `alpha-admin-auth` подписывает его после верного пароля ключом `/run/kinolune-login/key` (только root, новый после каждой загрузки). Взломанный демон доберётся до файлов тех, кто сейчас вошёл, но не остальных.
- **За пределы папки не выйти.** Пути открываются через `os.Root`: `..`, абсолютные ссылки и ссылки наружу не работают.
- **Загрузка.** Части по порядку; сколько уже есть, отвечает `GET …/upload`. Недокачанное лежит в закрытой части корзины и стирается через 7 дней. Готовый файл появляется сразу целым.
- **Корзина** общая с Samba: `.trash/<пользователь>` на том же диске, 30 дней. Версии — из снимков пула.
- **HTML и SVG** не показываются, только скачиваются: иначе чужая страница работала бы от имени администратора.

Проверка целиком: [`tests/files-container.sh`](tests/files-container.sh).

## Медиа-архив

DIST-023, решение — [ADR-NNNN](../../docs/adr/NNNN-media-archive-mergerfs-snapraid.md). `internal/archive` ведёт архив: каждый диск — своя btrfs в `/var/srv/archive/<имя>/<диск>`, mergerfs показывает их папкой `/var/srv/media/<имя>`, SnapRAID считает защиту на самом большом диске. `kinolune-archives.timer` раз в ночь запускает работу `kinolune-archive-<имя>.service`. Описание архива — в `/etc` и на каждом его диске, поэтому его можно подключить на другом сервере.

Проверка: `distro/admin/tests/archive-container.sh` (около 5 минут, 10 ГБ). Журнал на сервере — `journalctl -u 'kinolune-archive*'`.

## Версии файлов и резервные копии

DIST-027, решение — [ADR-NNNN](../../docs/adr/NNNN-pool-snapshots-and-backups.md).

- **Версии.** `alpha-snapshots.timer` раз в час делает снимки `media` и `photos` каждого пула и чистит старые (`internal/snapshots`). Лежат в `/var/srv/pools/<пул>/snapshots/`, в шаре видны только на чтение: в Windows — «Восстановить прежнюю версию». Последние дни защищены: полный пул перестаёт принимать запись, но их не теряет. При нехватке места уходят только версии, которые его держат; если пул заполнили сами файлы, версии остаются до 97 % занятого. Каждая новая версия сравнивается с суточной давности: пропало или переписано больше 20 % данных — чистка останавливается до решения администратора.
- **Копии.** `internal/backup` запускает restic: `alpha-backups.timer` раз в 15 минут ищет задания, которым пора, каждое идёт в `alpha-backup@<id>.service` (не больше 1 ГБ памяти). Место — диск или S3/B2; настройки и ключи — `/var/lib/alpha/backup`, только root. После каждой копии — проверка, раз в неделю — с чтением части данных, раз в месяц — пробное восстановление. Копируется одно задание за раз, восстанавливать из другого места можно одновременно.
- **Часы.** Если дата прыгнула, а с сетью время не сверено, копии по расписанию и чистка ждут, приходит уведомление; «Копировать сейчас» или «Сохранить версию сейчас» означает, что дата верна.
- **Ключ восстановления** показывается один раз. Без него и без самого сервера копию не прочесть. С ним она читается обычным `restic`, без Kinolune.
- **Личные папки** лежат на системном диске в сабволюме `@users` (`kinolune-personal-folders.service` монтирует его при старте и один раз переносит папки из `/var`). Версии у них такие же, в API это пул `@system`.
- **Чего нет:** приёма копий с другого Kinolune OS.

Вручную на сервере: `systemctl start alpha-snapshots.service`, `systemctl start alpha-backup@<id>.service`, журнал — `journalctl -u 'alpha-backup@*'`.

## Уведомления наружу

DIST-073, `internal/notify/outside.go` и `mail.go`. Уведомление записывает тот, кто его поднял. Отправляет отдельная служба: `kinolune-notify.path` запускает её сразу, `kinolune-notify.timer` каждые 5 минут для того, что ждёт.

- **Куда.** Почта (свой ящик и пароль приложения, только шифрованное соединение) и тема ntfy. Настройки в `/etc/alpha/notify.json`, читает только root; пароль почты наружу не отдаётся ни страницей, ни журналом. Если сменить сервер почты, пароль надо ввести заново.
- **О чём.** Копии, место и батарею можно отключить. Про диски сообщается всегда.
- **Тихие часы** по часам сервера. Критичное и всё про диски приходит и ночью, остальное утром, одним письмом.
- **Сбой.** Попытки всё реже, от 5 минут до 6 часов: почта запирает ящик, если часто пробовать неверный пароль. Старше суток не отправляется. Что уже ушло, записано в `/var/lib/alpha/notify-sent.json`.

На сервере: `journalctl -u kinolune-notify`.

## Действия с диском

DIST-070, `internal/disks` и `internal/privhelper/disks.go`. Настройки лежат в `/var/lib/alpha/disks.json`.

- **Проверка.** Диск проверяет себя сам (`smartctl -t`): быстрая занимает две минуты, полная читает весь диск и идёт часами. Ход и итог видны в истории задач, проверку можно остановить. Ошибка поднимает уведомление `disk_check_failed`.
- **Лампа** мигает минуту. Если у корзины есть своя лампа (`/sys/class/enclosure`), включается она. Если нет, диск читается рывками и мигает лампой работы.
- **Номер отсека** привязан к гнезду (`/dev/disk/by-path`), а не к диску: переставленный диск показывает номер нового места. У USB отсеков нет.
- **Стирание** только для свободного диска и с паролем администратора. Быстрое убирает разметку, полное пишет нули по всему диску (перед продажей). Диск открывается с `O_EXCL`: занятый ядро не отдаст.
- **Запасной диск** стирается, когда его назначают. Через 10 минут после того, как хранилище потеряло диск, `alpha-pool-health.timer` ставит на его место самый маленький подходящий запасной. Если на диске что-то появилось, он не трогается. Попытка одна, дальше решает человек.

Проверка: `distro/admin/tests/spare-container.sh` (1 минута, btrfs и systemd). Проверку SMART и лампу пробуют на настоящей машине: `smartctl -a /dev/sdX`, `journalctl -u 'kinolune-disk-*' -u kinolune-blink`.

## Приложения в контейнерах

DIST-050, решение — [ADR-NNNN](../../docs/adr/NNNN-kinolune-os-apps-podman-quadlet.md). `internal/apps` ведёт приложения: запись в `/var/lib/alpha/apps/<id>.json` (только root, пароли рядом в `*.env`), из неё делаются юниты Quadlet и systemd. Запускает Podman, следит systemd, постоянной своей службы нет.

- **Откуда.** Каталог — файлы Compose с полем `x-kinolune` в `internal/apps/catalog/`; новый файл проверяет `go test ./internal/apps`. Свой Compose читает тот же код: чего дать нельзя (`privileged`, сокет Docker, сеть машины), он называет по имени.
- **Данные** — сабволюм `/var/srv/pools/<пул>/apps/<id>` и копия записи рядом. Удалённое приложение оставляет данные, его можно вернуть одной кнопкой, и на другом сервере с этими дисками тоже.
- **Работа в фоне.** Установка, обновление, возврат и перенос идут в `kinolune-appjob-<id>.service`, шаг записан в `phase`. После выключения света `alpha-apps.service` доводит начатое до конца или возвращает как было.
- **Обновление** нажимает человек. Перед ним делается снимок данных; версия, которая не запустилась за отведённое время, возвращается вместе с данными. `alpha-apps-newer.timer` раз в день смотрит, есть ли новее.
- **Папки** открывает помощник, не идя по ссылкам, и монтирует в `/run/kinolune-apps/<id>`. Номера пользователей внутри на машине ничьи, файлы в общих папках принадлежат группе `alpha-users`.
- **Сеть.** `/usr/share/alpha/apps.nft`: к портам приложений пускают только из домашней сети, приложениям закрыта сама машина, кроме имён.

Проверка: `distro/admin/tests/apps-container.sh` — systemd, Podman и два пула btrfs в контейнере. SELinux и firewalld она не проверяет, это делает QEMU. На сервере: `systemctl list-units 'kinolune-app*'`, `journalctl -u 'kinolune-app*'`.

## Источник питания с батареей

DIST-076. ИБП по USB находится сам: `kinolune-ups.service` спрашивает сканер NUT при старте и когда в USB что-то вставили, запускает драйвер NUT и слушает его сокет (`internal/ups`). Сервера и монитора NUT нет: им нужны пароли и порт в сети.

- **Когда выключается.** Источник сам сказал «батарея садится»; заряд дошёл до порога (30 %, меняется `PUT /api/v1/ups`); осталось не больше 3 минут; источник замолчал на батарее. Мигание света короче 10 секунд не считается.
- **После выключения** файлы уже закрыты, и `system-shutdown/kinolune-ups` просит источник снять питание и дать его снова, когда свет вернётся: сервер включается сам. Если источник так не умеет, нужна настройка BIOS «включаться при подаче питания».
- **Источник не на USB:** секция `ups.conf` из документации NUT в `/etc/kinolune/ups.conf`.

Проверка с настоящим драйвером и поддельным источником: `distro/admin/tests/ups-container.sh` (2 минуты). На сервере: `cat /run/kinolune-ups/status.json`, `journalctl -u kinolune-ups`.

## История задач

DIST-066. `GET /api/v1/tasks` отдаёт всё, что делалось на сервере: кто начал, ход, итог, причина сбоя. Последние 1000 записей, не старше полугода (`internal/tasks`, файл `/var/lib/alpha/tasks/tasks.json`).

- **Изменения через API** записываются сами. Таблица `taskOf` в `internal/server/tasks.go` говорит, какой маршрут как назвать; новый маршрут надо внести в неё или в `noTask`, иначе упадёт `TestEveryChangeIsInTheHistory`. Отказ сразу (неверный пароль, занятое имя) задачей не считается.
- **Долгие работы** (копия, восстановление, перенос папки, перестройка хранилища, защита архива, проверка дисков) записывает тот, кто их делает: `privhelper.RunJob`, `alpha-notify scrub`. Имя начавшего он берёт из записки, которую оставил API.
- **Что идёт сейчас**, держит замок на файле в `/run/kinolune-tasks`. Программа упала или сервер выключился — замок снят, и задача становится «прервана», а не висит вечно.
- **Остановить** (`POST /api/v1/tasks/{id}/stop`) можно копию, перенос папки и проверку дисков: сделанное остаётся целым. Перестройку хранилища отменяют на её странице, с паролем.

Загрузки обновлений, которые система начала сама по расписанию, в историю не попадают: о них говорит страница обновлений.

## Сессии и защита

| Что | Как |
|---|---|
| Cookie | `__Host-alpha_admin`: `Secure`, `HttpOnly`, `SameSite=Strict`, `Path=/`, без `Domain`; в памяти хранится только SHA-256 токена |
| Время жизни | 30 минут без действий, не больше 12 часов; до 10 сессий на пользователя. Перезапуск демона (и обновление ОС) завершает все сессии |
| CSRF | на каждый `POST/PUT/DELETE` — заголовок `X-CSRF-Token` (выдаётся при входе и в `GET /api/v1/session`); заголовок `Origin`/`Referer`, если есть, должен совпадать с хостом. Вход тоже проверяет `Origin` и принимает только `application/json` |
| Перебор паролей | 10 попыток в минуту с адреса; 5 неверных паролей к одной учётной записи с одного адреса — блокировка пары на 5 минут (дальше 10, 20… до часа); 20 неверных с адреса по любым учётным записям — адрес на 15 минут. Ответ `429 locked` с `Retry-After`. Блокируется пара «учётная запись + адрес», а не вся учётная запись: чужое устройство в сети не может запереть владельца |
| Только LAN | соединения с публичных адресов закрываются до TLS-рукопожатия. «LAN» — домашняя сеть: loopback, 10/8, 172.16/12, 192.168/16, `fc00::/7`, `fec0::/10`, плюс link-local (ноутбук, подключённый к NAS кабелем напрямую). CGNAT 100.64/10 — **не** домашняя сеть (там другие абоненты провайдера, BUG-048, как у медиасервера в ADR-0162); Tailscale и подобные — только явно, `-allow-net`. То же продублировано в юните (`IPAddressAllow=`/`IPAddressDeny=any`) |
| TLS | самоподписанный ECDSA P-256 на 10 лет, создаётся при первом запуске в `/var/lib/alpha/admin/tls-{cert,key}.pem` (ключ 0600) и переживает перезагрузки и обновления ОС; имена `<hostname>`, `<hostname>.local`, `localhost`, 127.0.0.1, ::1. Отпечаток SHA-256 — в `GET /api/v1/info` для пиннинга в приложении (как у медиасервера, SRV-004). Чтобы выпустить новый, удалить оба файла и перезапустить сервис |
| Перезагрузка и выключение | в два шага: первый `POST /api/v1/power/reboot` отвечает `409 confirmation_required` с одноразовым токеном (60 с, привязан к сессии и действию) и списком «что сейчас мешает» (ингибиторы logind: идёт фильм, обновление); повтор с `{"confirm": "<токен>"}` выполняет |
| Журнал действий | каждый вход, отказ, блокировка и изменяющее действие пишется в журнал с пользователем и адресом: `journalctl -u alpha-admin -o cat \| jq` |

## API кратко

| Метод и путь | Вход | Что |
|---|---|---|
| `GET /healthz`, `GET /api/v1/info`, `GET /api/v1/openapi.yaml` | — | живость, версия ОС и отпечаток TLS, описание API |
| `POST/GET/DELETE /api/v1/session` | — / да | вход, текущая сессия (и CSRF-токен), выход |
| `GET /api/v1/system` | да | имя, версия ОС, ядро, uptime, нагрузка, память, данные установки (`/var/lib/alpha/install.json`, DIST-005) |
| `GET /api/v1/services[/{unit}]` | да | состояние наших сервисов (systemd) |
| `POST /api/v1/services/{unit}/restart` | да | перезапуск (медиасервер, админка, обновления, SMB, wsdd, Avahi, smartd, chrony) |
| `GET /api/v1/services/{unit}/journal?lines=N` | да | последние строки журнала сервиса |
| `GET /api/v1/network`, `GET /api/v1/network/connections` | да | состояние NetworkManager, интерфейсы и адреса; сохранённые подключения (без секретов) |
| `POST /api/v1/network/connections/{uuid}/up\|down`, `PUT /api/v1/network/wireless` | да | включить/выключить подключение, радио Wi-Fi |
| `PUT /api/v1/network/connections/{uuid}/address`, `POST /api/v1/network/address-change/confirm`, `DELETE /api/v1/network/address-change` | да | сменить адрес (DIST-039): DHCP или вручную, IPv6 включить или выключить. С кодом подтверждения, как перезагрузка; затем новые настройки действуют 60 с и без `confirm` возвращаются сами: точка возврата NetworkManager, на диск они до подтверждения не пишутся. Второй адрес сети и её свои DNS-серверы остаются. Ход, ответ роутера и поиск имён — `address_change` в `GET /api/v1/network`. Подробно — [console-tui-spec.md §5.4](../../docs/design/console-tui-spec.md) |
| `GET /api/v1/firewall`, `PUT /api/v1/firewall/openings/{name}` | да | зоны firewalld; открыть или закрыть наше: `media` (8487/tcp), `smb` (445/tcp; старый сервис `samba` считается открытым и убирается при закрытии), `discovery` (mDNS, WS-Discovery), `cockpit`, `ssh` — сразу и после перезагрузки. http/https админки из админки не закрываются |
| `GET /api/v1/users` | да | люди (UID ≥ 1000): администратор, пользователь NAS, есть ли пароль Samba |
| `POST /api/v1/users`, `PUT /api/v1/users/{name}/password\|admin`, `DELETE /api/v1/users/{name}` | да + `admin_password` | создать пользователя NAS (группа `alpha-users`, пароль ОС и Samba, папки в `Users` и `TimeMachine`), сменить пароль, дать или снять права администратора, удалить (папки сохраняются как `deleted-<имя>-<время>` для `root:wheel`) |
| `GET\|PUT /api/v1/sharing` | да | общие папки Samba: `media_guest_read` (чтение `Media` без пароля, по умолчанию выключено), `time_machine`; конфиг проверяется `testparm` и перечитывается |
| `GET\|PUT /api/v1/ssh` | да | SSH (по умолчанию выключен, только ключи): включить или выключить `sshd` вместе с открытием `ssh` в firewall |
| `GET\|PUT /api/v1/notify`, `POST …/test` | да | куда сообщать (DIST-073): почта, ntfy, темы, тихие часы; проверочное уведомление |
| `GET /api/v1/disks`, `POST /api/v1/disks/{dev}/mount\|unmount` | да | диски, разделы, сводка SMART (ATA и NVMe: статус, температура, часы, плохие сектора); монтирование файловых систем с данными. Файловые системы самой ОС (из `install.json` и смонтированные в `/`, `/sysroot`, `/boot`, `/var`…) не трогаются; отмонтировать можно только то, что под `/var/srv`, `/srv`, `/run/media`, `/media` |
| `POST /api/v1/disks/{dev}/check`, `PUT …/{lamp\|spare}`, `POST …/{erase\|overwrite}`, `PUT /api/v1/disks/bays` | да (+ `admin_password` для запасного и стирания) | действия с диском (DIST-070). В теле `id` диска из списка: имя `sdb` могло перейти к другому |
| `GET /api/v1/storage`, `POST /api/v1/storage/plan`, `POST /api/v1/storage/pools` | да (+ `admin_password` для пула) | пулы данных (DIST-015). Пользователь выбирает цель, не уровень RAID: `max_space` (btrfs single), `mirror` (btrfs raid1), `balanced` (mdadm RAID 5 под btrfs; на двух дисках — зеркало), `safe` (btrfs raid1c3 на трёх, mdadm RAID 6 на четырёх и больше). План показывает ёмкость, как её посчитает btrfs, сколько дисков может отказать и сколько места не войдёт. Создание: диски ещё раз проверяет помощник (целые, без ОС, не смонтированы, не в массиве), `wipefs`, массив, `mkfs.btrfs`, сабволюмы `media`, `photos`, `backups`, юниты `var-srv-pools-<имя>.mount` и `var-srv-media-<имя>.mount` (`multi-user.target`: сбой диска с данными не мешает загрузке). Сабволюм `media` сразу виден как `/var/srv/media/<имя>`: в общей папке Media и в медиатеке сервера. Делает отдельный помощник `alpha-admin-storage@.service` (тот же бинарник с `-ops storage`: доступ к дискам и `mount`, больше ничего); помощник пользователей пулы не трогает |
| `GET\|POST /api/v1/snapshots`, `GET …/{пул}/{сабволюм}/{id}/files` | да | версии файлов в пулах (DIST-027): список, сделать сейчас, папка версии в сравнении с нынешним |
| `PUT …/{сабволюм}/policy`, `POST /api/v1/snapshots/{пул}/resume`, `DELETE …/{id}` | да + `admin_password` | сколько хранить; продолжить чистку после «необычно много изменений»; удалить версию |
| `GET /api/v1/files`, `GET …/{место}/list\|file\|zip\|versions` | да, любой пользователь NAS | файлы в браузере (DIST-049): свои места, папка, файл или его часть, архив, прошлые версии |
| `GET\|PUT\|DELETE /api/v1/files/{место}/upload`, `POST …/folder`, `POST …/do/{delete\|restore\|erase\|move\|revert}` | да, любой пользователь NAS | загрузка с продолжением, новая папка, корзина, перенос и копия, возврат версии |
| `GET /api/v1/file-tasks`, `DELETE …/{id}` | да, любой пользователь NAS | долгие переносы: ход и остановка |
| `POST /api/v1/restore/file\|subvolume\|backup` | да (+ `admin_password` для замены, всей папки и копии) | вернуть файл рядом или на место; всю папку пула; папку из резервной копии |
| `GET\|POST /api/v1/apps`, `GET …/catalog`, `POST …/compose`, `PUT\|DELETE …/{id}`, `POST …/{id}/{действие}`, `GET …/{id}/log` | да (+ `admin_password`, чтобы увидеть пароли или стереть данные) | приложения в контейнерах (DIST-050): каталог, свой Compose, запуск, обновление и возврат, перенос на другой пул, журнал |
| `/api/v1/backups…` | да (+ `admin_password` для всего, что меняет место, состав или ключ) | резервные копии: диски, создать, подключиться по ключу восстановления, подтвердить ключ, запустить, остановить, новый ключ, забыть |
| `POST /api/v1/storage/pools/{name}/replace` | да + `admin_password` | замена диска (DIST-017). `GET /api/v1/storage` отдаёт у пула `health`: `ok`, `degraded`, `rebuilding` с долей готового, диски со статусом (`failed`, `missing`, …). `ok` — только у пула, который смонтирован, полон и проверен; `checking` — в пул вернулся диск со старыми данными, обе копии сравниваются; `down` с полем `problem` — все диски на месте, но пул не смонтирован; `old_disks` — заменённые диски, которые ещё в машине (BUG-396). mdadm — по sysfs, btrfs — по `filesystem show`, `device stats` и `replace status`; диск, пропавший из `/dev`, считается выбывшим. Замена: новый диск проверяется и стирается, у mdadm отказавшие и пропавшие удаляются из массива и добавляется новый (`--add`), у btrfs — `btrfs replace start` пропавшего devid. Замена, вторая копия и сравнение копий btrfs идут в своих юнитах `kinolune-replace-*`, `kinolune-mirror-*` и `kinolune-check-*`; единственное место, которое их запускает, — `poolScript` в `internal/storage/health.go`, и перед началом он сверяет точку монтирования и UUID. Восстановление идёт в фоне, страница «Диски» показывает прогресс. Пулы btrfs без диска дают уведомление (`alpha-pool-health.timer`, каждые 5 минут); у массивов mdadm это делает `mdmonitor`, и его событие о конце восстановления снимает уведомление |
| `GET …/storage/archives/found`, `POST …/archives/attach`, `PUT\|DELETE …/archives/{name}`, `POST …/archives/{name}/add\|replace\|sync\|detach` | да (+ `admin_password`, кроме имени и обычной защиты) | медиа-архив (DIST-023): диски разного размера, один защищает остальные. Создаётся как пул с целью `archive`; состояние — `archives` в `GET /api/v1/storage` |
| `GET /api/v1/notices`, `POST /api/v1/notices/{id}/read` | да | уведомления системы (DIST-016): отказ или пропажа диска пула (`mdadm --monitor` → `alpha-notify mdadm`), предупреждения SMART (`smartd -M exec` → `alpha-notify smartd`), ошибки scrub, мало места (85 % и 95 %). Одна проблема — одно уведомление со счётчиком; код и параметры, текст — на стороне страницы. Хранятся в `/var/lib/alpha/notify` (группа `alpha-admin`); главная страница показывает непрочитанные |
| `GET /api/v1/power`, `POST /api/v1/power/{reboot\|poweroff}` | да | ингибиторы; перезагрузка и выключение с подтверждением |
| `/api/v1/system/update…` | да | прокси к `alpha-updated` (DIST-009): `GET ""` → `/v1/update`, `GET /status`, `POST /check`, `POST /download`, `POST\|DELETE /apply`, `POST /rollback`, `GET\|PUT /settings`. `POST /apply` и `/rollback` без `confirm_token` отвечают `409 confirmation_required` с одноразовым кодом на 60 с, как `power` (DIST-039). Пробрасывается только эта таблица, тела и коды ответов — как у агента; если сокет не отвечает — `502 update_agent_unavailable` |

Тот же API без сети и сертификата доступен на самой машине через `/run/alpha-admin/console.sock` (DIST-039, для `kinolune-console`). Сокет останавливается и выключается вместе со службой: `systemctl disable --now alpha-admin.service` закрывает и веб-управление, и терминал. Вход, CSRF и подтверждения те же, в том числе для root; вместо адреса в журнале и ограничении попыток стоит `local:uid=N`.

Успешный вход любого пользователя NAS (и администратора, и того, кому отвечено «Нет прав администратора») заодно ставит тот же пароль для общих папок: так пароль, сменённый в консоли через `passwd`, доходит до Samba.

Ошибки: `{"error": "<код>", "message": "<текст>"}`, коды перечислены в OpenAPI.

```bash
H=https://kinolune.local
curl -sk -c jar -H 'Content-Type: application/json' -d '{"username":"anna","password":"…"}' $H/api/v1/session
CSRF=$(curl -sk -b jar $H/api/v1/session | jq -r .csrf_token)
curl -sk -b jar $H/api/v1/services | jq '.services[] | {name, active_state}'
curl -sk -b jar -H "X-CSRF-Token: $CSRF" -X POST $H/api/v1/services/smb.service/restart
curl -sk -b jar -H "X-CSRF-Token: $CSRF" -X POST $H/api/v1/power/reboot        # → confirm_token
```

## Файлы в образе

| Путь | Что |
|---|---|
| `/usr/libexec/alpha/alpha-admin` | демон (статический, `CGO_ENABLED=0`) |
| `/usr/libexec/alpha/alpha-admin-auth` | помощник проверки пароля (cgo, libpam), собирается с `-tags pam` |
| `/usr/lib/systemd/system/alpha-admin.service` | демон, песочница, `IPAddressAllow` только LAN |
| `/usr/lib/systemd/system/alpha-admin-auth.socket`, `alpha-admin-auth@.service` | сокет помощника (`Accept=yes`, 0600 `alpha-admin`) и его экземпляр |
| `/usr/libexec/alpha/alpha-admin-priv` | помощник пользователей, Samba и SSH (cgo, libpam, `-tags pam`); `render-samba` — рендер конфига при загрузке |
| `/usr/lib/systemd/system/alpha-admin-priv.socket`, `alpha-admin-priv@.service` | его сокет (`Accept=yes`, 0600 `alpha-admin`) и экземпляр |
| `/usr/libexec/alpha/alpha-admin-files`, `alpha-admin-files.socket`, `alpha-admin-files@.service` | помощник файлов (DIST-049) и его сокет |
| `/usr/lib/systemd/system/alpha-samba-config.service` | до `smb.service`: рендер `smb.conf.d/kinolune.conf`, импорт пароля Samba из установщика, папки пользователей |
| `/usr/lib/systemd/system/alpha-ssh-firstboot.service`, `/usr/libexec/alpha/alpha-ssh-firstboot` | один раз: SSH включается только на свежей установке с ключами; на обновлённой системе состояние SSH не меняется |
| `/var/lib/alpha/samba/settings.json` | настройки общих папок (без секретов) |
| `/usr/lib/sysusers.d/alpha-admin.conf` | системный пользователь и группа `alpha-admin` |
| `/usr/share/polkit-1/rules.d/50-alpha-admin.rules` | что пользователю `alpha-admin` можно делать через D-Bus |
| `/etc/pam.d/alpha-admin` | PAM-сервис проверки пароля |
| `/var/lib/alpha/admin/` | сертификат и ключ TLS (`StateDirectory=`, 0700) |

В образ добавлены пакеты `udisks2` и `polkit`. Бинарники собираются в стадии `admin-build` `distro/Containerfile` компилятором Go из той же закреплённой базы Fedora; модули Go (`godbus/dbus` — BSD-2-Clause, `msteinert/pam` — BSD-2-Clause, `golang.org/x/sys` — BSD-3-Clause) скачиваются через module proxy и сверяются с `go.sum`.

Флаги демона: `-listen` (`:443`), `-http-listen` (`:80`, пусто — выключить), `-state-dir`, `-auth-socket`, `-updated-socket`, `-install-info`, `-version-file`, `-admin-groups` (`wheel,alpha-admin`), `-allow-net` (дополнительные сети через запятую в CIDR, например `100.64.0.0/10`), `-allow-public`, `-journalctl`, `-log-level`.

**Tailscale и подобные VPN.** Их адреса — из CGNAT 100.64/10, тот же диапазон, что у провайдеров без белого адреса, поэтому по умолчанию закрыты. Открыть админку для своей сети Tailscale — drop-in `systemctl edit alpha-admin` (непустой `IPAddressAllow=` в drop-in добавляет диапазон к списку юнита):

```ini
[Service]
IPAddressAllow=100.64.0.0/10
ExecStart=
ExecStart=/usr/libexec/alpha/alpha-admin -allow-net 100.64.0.0/10
```

Делайте это, только если NAS сам не получает адрес 100.64/10 от провайдера (`ip -4 addr`): иначе форму входа увидят соседи по провайдеру. Для своей tailnet можно указать её точный диапазон вместо всего /10.

**Открыть админку не только для LAN** (не рекомендуется; лучше Tailscale, как выше): drop-in `systemctl edit alpha-admin` с

```ini
[Service]
IPAddressAllow=
IPAddressDeny=
ExecStart=
ExecStart=/usr/libexec/alpha/alpha-admin -allow-public
```

## Разработка и тесты

```bash
cd distro/admin
gofmt -l . ; go vet ./... && go test -race ./...    # или: just distro::admin-test
go vet -tags pam ./...                              # нужен pam-devel и cgo
```

- `internal/system/fakebus` поднимает **приватную шину** (`dbus-daemon` с собственным конфигом во временном каталоге) и на ней — фейковые systemd, logind, NetworkManager, firewalld и UDisks2 с теми же именами, путями, интерфейсами и сигнатурами, что у настоящих. Клиенты `internal/system` и весь HTTP-слой тестируются через настоящий D-Bus, включая отказ polkit (`AccessDenied`). Без `dbus-daemon` эти тесты пропускаются; `ALPHA_ADMIN_REQUIRE_DBUS=1` (CI) делает пропуск ошибкой.
- `internal/server` — вход только администраторов («Нет прав администратора» для остальных), cookie, CSRF и `Origin`, блокировка и `Retry-After`, все маршруты, подтверждение перезагрузки, прокси к фейковому `alpha-updated` на unix-сокете (включая недоступный сокет), покрытие OpenAPI.
- `internal/auth` — сессии (простой, максимум, лимит на пользователя), блокировки и лимит попыток на подменённых часах.
- `internal/authhelper`, `cmd/alpha-admin-auth` — протокол помощника, отказ в чужом `SO_PEERCRED`, тайм-аут; `TestRealPAM` — **настоящий PAM** с тестовыми учётными записями.
- `internal/netpolicy`, `internal/tlscert` — классификация адресов, отбрасывание публичных клиентов, сертификат переживает перезапуск.
- `internal/privhelper` — операции помощника на подменённых командах и PAM: аргументы команд (пароли только в stdin), повторная проверка пароля администратора, защита последнего администратора и себя, удаление с сохранением папок, откат настроек, если `testparm` отказал, импорт пароля из установщика, протокол по настоящему unix-сокету. `internal/samba` — рендер конфига; golden-тест сверяет файл образа `rootfs/etc/samba/smb.conf.d/kinolune.conf` с `Render` (`go test ./internal/samba -update`).
- [`tests/address-container.sh`](tests/address-container.sh) — смена адреса через API против настоящих NetworkManager, polkit и `systemd-resolved` в контейнере базового образа (~4 мин).
- [`tests/files-container.sh`](tests/files-container.sh) — файлы в браузере (DIST-049): настоящий демон по HTTPS, помощники, `smbd` и два пула btrfs; обрыв загрузки, права в сравнении с Samba, ссылки наружу, корзина, версии, перенос между дисками.
- [`tests/samba-container.sh`](tests/samba-container.sh) — настоящие `alpha-admin-priv` (с PAM), `useradd`/`smbpasswd`/`pdbedit` и `smbd` в контейнере Fedora, проверки `smbclient` ([`tests/samba_check.py`](tests/samba_check.py)): импорт пароля установщика, анонимный доступ запрещён, папки и права, создание и удаление пользователей, синхронизация пароля, чтение `Media` для гостя.
- [`tests/pam-container.sh`](tests/pam-container.sh) — всё сразу в одноразовом контейнере Fedora: учётные записи (wheel, обычная, заблокированная, системная), наш PAM-файл, `TestRealPAM`, сборка как в образе, `go test -race`.
- [`tests/vm-admin-e2e.sh`](tests/vm-admin-e2e.sh) — сквозной тест в QEMU: образ из этой ветки, установка на диск, второй пустой диск; по SSH проверяются юниты и права, затем [`tests/vm_api_check.py`](tests/vm_api_check.py) ходит в настоящий API: вход PAM администратора, отказ «Нет прав администратора» обычному пользователю, cookie, CSRF, блокировка, перезапуск smb, журнал, Wi-Fi, firewalld (runtime и permanent), монтирование и отмонтирование btrfs на втором диске, отказ трогать системную ФС, прокси к фейковому `alpha-updated` на его сокете, LAN-фильтр (адрес 192.168/16 обслуживается, 203.0.113.0/24 — нет), перезагрузка с подтверждением, тот же сертификат после перезагрузки. DIST-018 ([`tests/vm_samba_check.py`](tests/vm_samba_check.py) и `smbclient` снаружи VM через проброс порта QEMU и firewall VM): SSH включён при первой загрузке, потому что ключи переданы, только ключи; firewall без NetBIOS и SSH-пароля; конфиг отрисован при загрузке, метки SELinux; пользователь, созданный через API, пишет в свою папку и `Media`, чужую не читает; анонимный доступ запрещён, затем чтение `Media` для гостя; закрытие открытия `smb` закрывает SMB снаружи; SSH выключается и включается через API; настройки и закрытый порт переживают перезагрузку. `QEMU_EXEC="docker exec <контейнер>"` запускает QEMU во вспомогательном контейнере.
- [`tests/vm-ui-e2e.sh`](tests/vm-ui-e2e.sh) — веб-интерфейс в QEMU: две версии образа в локальном реестре, установлена первая; Chromium (Playwright, [`tests/ui_update_rollback.py`](tests/ui_update_rollback.py)) входит, проверяет обновление, ставит его, ждёт перезагрузку, затем откатывает; потом скрипт по журналу в VM сверяет, какая версия работала в каждой из трёх загрузок. Снимки экрана — `distro/.work/ui-e2e/`. Playwright берётся из контейнера `mcr.microsoft.com/playwright/python` (или `PLAYWRIGHT_RUN=python3`).
