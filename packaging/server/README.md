<!-- SPDX-License-Identifier: MPL-2.0 -->

# Сервер Kinolune: Docker и службы ОС (SRV-018)

Медиасервер Kinolune (бинарь `alpha-media`) отдаёт вашу медиатеку приложениям Kinolune в домашней сети. Работает у вас, без облака. Порт **8487/tcp** (HTTPS с самоподписанным сертификатом, приложения пиннят его отпечаток), приложения находят сервер сами по mDNS (`_projectalpha._tcp`, UDP 5353).

Решения и устройство — [ADR-0184](../../docs/adr/0184-server-builds-and-image.md). Для пользователей — [«Свой сервер одной командой»](../../docs/user/ru/13-server.md): `install-server.sh`, дальше страница сервера (`server/web`, SRV-026) или мастер в приложении (SRV-021).

| Способ | Файлы |
|---|---|
| **Одной командой**: Docker (Linux, macOS) или служба (Debian/Ubuntu, Fedora, Arch) | `install-server.sh` |
| Docker / Docker Compose (Linux amd64, arm64) | `Dockerfile`, `docker/compose.yaml` |
| systemd (Linux) | `systemd/kinolune-server.service`, `systemd/kinolune-server.sysusers` |
| launchd (macOS) | `launchd/org.kinolune.server.plist` |
| Служба Windows | `windows/kinolune-server.xml` (WinSW) |

## Одной командой (SRV-026, SRV-027)

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker
```

`https://kinolune.com/install.sh` — этот самый `install-server.sh`: репозиторий сайта закрепляет коммит и SHA-256 и сверяет их при сборке. `--docker` — контейнер `kinolune-server`; если Docker нет, скрипт ставит Docker Engine из репозитория Docker (Debian, Ubuntu, Fedora, RHEL и родственные) или из пакетов Arch и проверяет его настоящим контейнером. В группу `docker` пользователя не добавляет: это права root. Без параметра: есть Docker — контейнер, нет — служба systemd через `sudo`. Последняя строка скрипта запускает всё остальное, поэтому оборванная загрузка ничего не делает. Без терминала первая установка требует `--yes`. Две команды сразу не работают: вторая ждёт десять секунд и отказывается.

**Обновление не ломает сервер (обоими способами).** До замены файлы каталога данных (базы, ключи, настройки, без кэша) копируются: в Docker — в `.before-update` того же тома, у службы — в `/var/lib/kinolune-server.before-update` (root). Новая версия меняет базы, и старая их потом не откроет. Новая не запустилась — возвращаются прежняя программа и прежние данные, а то, что оставила неудачная версия, лежит в `.failed-update-<дата>` (последние две-три). После выключения питания следующий запуск команды сначала смотрит, кто работал с данными: сервер, который после обрыва работал, остаётся со своими данными, копия поверх них не кладётся.

**Сам, ночью:** `--nightly on` ставит таймер systemd `kinolune-server-night` (SRV-035). Между 3 и 5 часами, когда сервером не пользуются, он ставит следующий выпуск, если подпись `SHA256SUMS`, установщика и образа сходится. Файлы — в `/usr/local/lib/kinolune-server-night`, журнал — `journalctl -u kinolune-server-night`. `--nightly off` и `--uninstall` убирают его.

Контейнер работает без root и capabilities, папки с медиа подключены только для чтения по тем же путям; данные — в томах `kinolune-server-data` и `kinolune-server-keys`, порт и папки — в метках контейнера (`app.kinolune.port`, `app.kinolune.media`). Образ — `:latest`, а если в этом выпуске ещё нет веб-страницы (метка `app.kinolune.web-setup`) — `:edge`, и скрипт об этом пишет; свой — `KINOLUNE_IMAGE`. Проверки: `test/one-command-smoke.sh` (Docker с нуля: Debian, Ubuntu, Fedora), `test/docker-install-smoke.sh` (чистая Ubuntu с Docker), `test/install-smoke.sh` (служба), `test/install-safety-smoke.sh` (обрывы, два запуска сразу, чужие файлы и контейнеры, фильмы внутри папки данных), `tools/qa/web-setup/run.sh` (мастер в браузере).

## Linux: служба (SRV-020)

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
```

Ставит программу последнего выпуска вместе с нашим LGPL FFmpeg и нужными библиотеками (`/usr/local/lib/kinolune-server`; без FFmpeg у файлов нет длительности, дорожек и HDR) `server-v*` (проверка `SHA256SUMS`, а при наличии `cosign` — и его keyless-подписи, без которой установки нет), пользователя `kinolune-server`, `/var/lib/kinolune-server`, службу systemd из `systemd/`; если активен firewalld или ufw — открывает 8487/tcp и 5353/udp только для частных сетей и записывает, какие правила добавил: удаляет потом только их. Обновление правил не трогает, если порт прежний. Повторный запуск — обновление, `--uninstall` — удаление с сохранением данных, `--uninstall --purge --yes` — вместе с данными. Пока выпуска нет: `--from-file kinolune-server-*.tar.gz` (артефакт CI) или `--from-image ghcr.io/denishumen/kinolune-server:edge`. Все параметры — `--help`.

## Docker

Образ: `ghcr.io/denishumen/kinolune-server` (linux/amd64 и linux/arm64, подписан cosign).

| Тег | Что это |
|---|---|
| `:latest`, `:<версия>` | выпуски сервера (тег `server-v<версия>`) |
| `:edge`, `:sha-<коммит>` | последняя сборка `main` |

### Compose (рекомендуется)

```bash
mkdir kinolune-server && cd kinolune-server
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
docker compose up -d   # править ничего не нужно; одна папка вместо домашних — KINOLUNE_MEDIA=/volume1/video в .env
docker compose logs -f
```

**Ключ секретов (BUG-044).** Ключ подписи токенов и ключи семьи устройств сервер хранит в зашифрованном `secrets.enc` в томе данных. Ключ шифрования лежит в отдельном томе `kinolune-keys` (`/var/lib/kinolune-keys/secrets.key`): при первом запуске сервер создаёт его сам (`ALPHA_MEDIA_SECRETS_KEY_CREATE=on`, права 0600, пользователь образа), готовить ничего не нужно. Копия или бэкап тома данных секреты не открывает. Сохраните ключ отдельно от бэкапа данных: `docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key` — без него сервер не откроет свои ключи, и устройства придётся подключать заново. Если том ключа потерян, сервер не стартует (новый ключ не открывает старые секреты) — верните файл в том или удалите `secrets.enc` и подключите устройства заново.

**Строже — Docker secret.** Если бэкап забирает все тома Docker разом, ключ окажется в нём рядом с данными. Тогда держите ключ файлом сами: `openssl rand -hex 32 > kinolune-secrets.key` (или скопируйте ключ из тома командой выше), а в `compose.yaml` замените том `kinolune-keys` секретом:

```yaml
    environment:
      ALPHA_MEDIA_SECRETS_KEY_FILE: /run/secrets/kinolune-secrets-key
    secrets:
      - kinolune-secrets-key
secrets:
  kinolune-secrets-key:
    file: ./kinolune-secrets.key
```

Подходит 64 hex-цифры, 32 байта или фраза от 32 символов; файл должен читаться uid 10001 (0644 подходит, строже — `sudo chown 10001 kinolune-secrets.key && sudo chmod 0400 kinolune-secrets.key`).

**Обновление со старого `compose.yaml` (без ключа):** скачайте новый `compose.yaml` и `docker compose up -d` — при первом запуске сервер создаст ключ, перешифрует секреты и удалит старый `secrets.key` из тома данных (в логе: `made a new key file` и `moved to the separate key file`). Если ключ потом убрать, сервер не стартует и подскажет `ALPHA_MEDIA_SECRETS_KEY_FILE` — новые пустые секреты он не создаёт.

**Ротация ключа подписи токенов** (если копия тома могла утечь): `docker compose stop && docker compose run --rm kinolune-server rotate-token-key && docker compose start` — все сессии завершаются, все входят заново; учётные записи, медиатека и семья устройств сохраняются. Пока сервер работает, команда откажется (`stop it first`).

Пока нет первого выпуска сервера, используйте `:edge`: `KINOLUNE_IMAGE=ghcr.io/denishumen/kinolune-server:edge docker compose up -d`. Аппаратное видео (`/dev/dri`) в `compose.yaml` закомментировано: иначе Compose не стартует на машине без GPU.

### docker run

```bash
sudo install -d -m 0755 /etc/kinolune-server
openssl rand -hex 32 | sudo tee /etc/kinolune-server/secrets.key >/dev/null
sudo chown 10001 /etc/kinolune-server/secrets.key && sudo chmod 0400 /etc/kinolune-server/secrets.key
docker run -d --name kinolune-server --restart unless-stopped \
  --network host \
  -v kinolune-data:/var/lib/kinolune-server \
  -v /etc/kinolune-server/secrets.key:/run/secrets/kinolune-secrets-key:ro \
  -e ALPHA_MEDIA_SECRETS_KEY_FILE=/run/secrets/kinolune-secrets-key \
  --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add DAC_OVERRIDE --cap-add CHOWN \
  --security-opt no-new-privileges -e ALPHA_MEDIA_READ_ONLY=on \
  -v /srv/films:/srv/films \
  --device /dev/dri --group-add "$(stat -c %g /dev/dri/renderD128)" \
  ghcr.io/denishumen/kinolune-server:latest
curl -k https://localhost:8487/health
```

- **`--network host`** нужен для mDNS: multicast не проходит через bridge-сеть Docker. Без него сервер работает (`-p 8487:8487`), но приложения не найдут его сами — адрес придётся ввести вручную.
- **Ключ секретов** — файл вне тома данных (`ALPHA_MEDIA_SECRETS_KEY_FILE`), см. выше про Compose. Вместо своего файла можно второй том и `-e ALPHA_MEDIA_SECRETS_KEY_CREATE=on`: `-v kinolune-keys:/var/lib/kinolune-keys -e ALPHA_MEDIA_SECRETS_KEY_FILE=/var/lib/kinolune-keys/secrets.key` — сервер создаст ключ сам. Без него ключ лежит в томе рядом с секретами, а `/etc/machine-id` в контейнере нет — сервер предупредит об этом в логе.
- **Данные** (медиатека, настройки, сертификат TLS, секреты) — в томе `/var/lib/kinolune-server`. Если вместо тома монтируете папку, отдайте её пользователю образа: `sudo chown -R 10001:10001 /путь/к/данным`.
- **Медиа** монтируйте по тому же пути, что на компьютере (`-v /srv/films:/srv/films`): тогда имена папок на странице сервера настоящие. Без `ALPHA_MEDIA_ROOTS` сервер в нашем образе (`ALPHA_MEDIA_CONTAINER=on`) сам показывает то, что подключено к контейнеру (`/proc/self/mountinfo`, `places::mounted`); если имя другое, рядом стоит настоящее. Не подключено ничего — страница скажет, что добавить.
- **Имя папки поменялось** (была `/media`, стала `/srv/films`): `ALPHA_MEDIA_MOVED=/media=/srv/films` — при запуске библиотеки переходят на новое место, если файлы там есть, а на старом их нет. Повторного распознавания не будет (SRV-033).
- **Весь компьютер (SRV-028, ADR «Сервер видит весь компьютер»):** так ставит `install-server.sh`. Папки верхнего уровня монтируются по своим путям, `ALPHA_MEDIA_ROOTS` их перечисляет, `ALPHA_MEDIA_WHOLE_COMPUTER=on` показывает их как `/`, `ALPHA_MEDIA_HOME` — с чего начинать выбор. Сервер остаётся пользователем 10001; закрытую домашнюю папку открывает `setfacl -m u:10001:rx ~`; `ALPHA_MEDIA_PASS` (`sudo`, `root`, `off`) и `ALPHA_MEDIA_INSTALL_COMMAND` ставит установщик, чтобы приложение показало верную команду, `alpha-media closed ПАПКА` печатает её же. Папки подключаются через `-v`: удалённую Docker создаст пустой, с `--mount` контейнер не запустился бы. Скрытые и системные папки и данные самого сервера не показываются и библиотекой не становятся; `[folders] roots` и `--media` — слово владельца, внутри них закрыты только скрытые.
- **Удалять фильмы с сервера (SRV-030, ADR «Сервер удаляет через хранителя»):** владелец удаляет их из приложения сразу или в корзину (`.kinolune-trash`, 30 дней), настраивать ничего не нужно. Делает это отдельный процесс `keep-files`: контейнер стартует от root, запускает его и сам становится пользователем 10001 без прав; для этого нужны `--cap-add` из примера. Хранитель трогает только медиа, субтитры, обложки и `nfo`. **Запретить удаление:** `-e ALPHA_MEDIA_KEEP_FILES=on` или подключите папку с `:ro`.
- **Только чтение по-настоящему:** `ALPHA_MEDIA_READ_ONLY=on` — сервер и FFmpeg отказываются от права менять файлы везде, кроме своих данных, ключа, `/tmp`, `[[storage.targets]]` и `[twitch] recordings_dir` (Landlock, ядро 6.2+; на 5.13–6.1 закрыто всё, кроме обрезания файла, который и так открыт всем). Когда фильмы удаляет хранитель, это включено само; папку для записи, заданную через API, тогда назовите в `[[storage.targets]]`. Без этого диск, подключённый после запуска с `rslave`, доступен для записи, хотя папка смонтирована `:ro`. Проверка: `docker run --rm <образ> can-lock` (код 0 — работает). У службы это же пишет `kinolune-server.service.d/folders.conf`; если нужна запись в папку, заданную через API, добавьте её в `[[storage.targets]]` или `ALPHA_MEDIA_READ_ONLY=off` в `/etc/kinolune-server/env`.
- **Аппаратное видео Intel/AMD (VA-API):** `--device /dev/dri` и группа-владелец `/dev/dri/renderD128` (`--group-add`; в compose — `RENDER_GID`/`VIDEO_GID`, узнать: `ls -ln /dev/dri`). Драйвер Intel (iHD, Broadwell и новее, в том числе N100) уже в образе для x86-64 — дополнительные 15 МБ загрузки. Драйвер AMD (Mesa) добавил бы ещё 105 МБ, образ стал бы почти втрое больше, поэтому его в готовом образе нет: соберите свой поверх нашего —

  ```dockerfile
  FROM ghcr.io/denishumen/kinolune-server:latest
  RUN apk add --no-cache mesa-va-gallium
  ```

  или из исходников с `--build-arg VIDEO_DRIVERS="intel amd"`.
- **Диск в приводе (PLAY-020):** `--device /dev/sr0:/dev/sr0:r` и группа-владелец `/dev/sr0` (`--group-add`; узнать: `ls -ln /dev/sr0`). Установщик передаёт приводы сам; USB-привод должен быть подключён до запуска контейнера. Монтировать диск не нужно: сервер читает его с устройства.
- **NVIDIA:** через CDI — поставьте `nvidia-container-toolkit`, выполните `sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml`, затем `docker run --device nvidia.com/gpu=all …` или блок `deploy` в compose (закомментирован в примере).
- **Первый запуск:** пока нет владельца, сервер создаёт одноразовый код настройки в `/var/lib/kinolune-server/setup-code.txt`, пишет путь в лог (`docker logs kinolune-server`) и отвечает `"setup_required": true` на `/health`. Показать код: `docker exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt` (в compose — `docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt`). Приложение спросит код при добавлении сервера (ADR-0162, ADR-0188); `install-server.sh` печатает его сам.
- **Обновление:** `docker compose pull && docker compose up -d` или `install-server.sh --docker`: он сначала копирует данные, меняет в вашем `compose.yaml` только номер версии и возвращает всё назад, если новая не запустилась (SRV-035).
- **Транскодирование (SRV-008):** в образе есть наш FFmpeg под LGPL-2.1+ — `ffmpeg` и `ffprobe` в `/usr/lib/kinolune-server` (сборка `tools/ffmpeg/server.sh`, H.264 — OpenH264, звук — AAC; GPL-энкодеров x264/x265 нет). Он добавляет к образу ≈ 36 МБ (без сжатия ≈ 31 → 67 МБ). Сервер перекодирует только для плееров, которые файл не откроют (браузер, Chromecast, AVPlayer, слабая сеть); остальным отдаёт файл как есть. Настройки — `[transcode]` в конфиге: `enabled`, `max_transcodes` (2), `idle_secs` (60), `ffmpeg`, `ffprobe`; выключить — `ALPHA_MEDIA_TRANSCODE=off`. **Видеокарта (SRV-009):** `[transcode] hwaccel = "auto"` (по умолчанию) при старте пробует NVENC, QSV, VA-API и др. коротким тестовым прогоном и берёт первый рабочий, иначе — OpenH264; HDR перекодируется в SDR (`tonemap_vaapi` на GPU или `zscale` на CPU). Результат и ошибки прогонов — `GET /api/v1/transcode/hwaccel` (администратор), повторить — `POST /api/v1/transcode/hwaccel/test`. FFmpeg в образе умеет VA-API, драйвер Intel лежит рядом, драйвер AMD ставится отдельно (выше); NVENC в образе нет (Alpine/musl, а `libcuda` — только glibc): для NVIDIA укажите в `[transcode] ffmpeg` свою LGPL-сборку FFmpeg с `--enable-nvenc`. Рабочие файлы — в `/var/lib/kinolune-server/cache/transcode`, очищаются при запуске.

### Проверка подписи

```bash
cosign verify ghcr.io/denishumen/kinolune-server:latest \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github.com/DenisHumen/kinolune/\.github/workflows/server\.yml@'
```

### Собрать образ самому

```bash
docker build -f packaging/server/Dockerfile -t kinolune-server .   # из корня репозитория
```

### Логотип образа

Аватар контейнера — знак v3 «Стеклянная луна» (DSN-058) на весь квадрат, в безопасной зоне круглой обрезки: [`design/brand/export/container/`](../../design/brand/export/container/) (`avatar-512.png`, `avatar-1024.png`). Образ несёт метку `io.artifacthub.package.logo-url` со ссылкой на `avatar-512.png`; у OCI нет стандартной метки логотипа. Аватар на Docker Hub и в GHCR (он берётся у владельца репозитория или организации) загружается вручную в настройках — это делает владелец.

## Бинарники

В GitHub Releases (`server-v<версия>`) и артефактах CI (`.github/workflows/server.yml`):

| Архив | Для чего |
|---|---|
| `kinolune-server-<версия>-x86_64-unknown-linux-musl.tar.gz` | любой Linux x86_64: программа, свои библиотеки и LGPL FFmpeg (`kinolune-server/` → `/usr/local/lib/kinolune-server`), без зависимостей от системы |
| `kinolune-server-<версия>-aarch64-unknown-linux-musl.tar.gz` | любой Linux arm64: Raspberry Pi 4/5, NAS |
| `kinolune-server-<версия>-x86_64-unknown-linux-gnu.tar.gz` | Linux x86_64 с glibc ≥ 2.39 (Ubuntu 24.04, Fedora 40, Debian 13) |
| `kinolune-server-<версия>-aarch64-unknown-linux-gnu.tar.gz` | то же для arm64 |

Контрольные суммы — `SHA256SUMS`. Если сомневаетесь — берите musl.

В архивах musl есть наш LGPL FFmpeg: сервер анализирует им файлы и перекодирует. Если в системе есть свой `ffmpeg`, для перекодирования берётся он: он знает драйверы видеокарты. Другой — `[transcode] ffmpeg` / `ALPHA_MEDIA_FFMPEG`. В архивах gnu FFmpeg нет: нужны библиотеки FFmpeg 7–9 и программы из системы.

## systemd (Linux)

```bash
tar -xzf kinolune-server-*-x86_64-unknown-linux-musl.tar.gz && cd kinolune-server-*/
sudo cp -R kinolune-server /usr/local/lib/
sudo install -m 0755 alpha-media /usr/local/bin/alpha-media
sudo install -m 0644 systemd/kinolune-server.service /etc/systemd/system/
sudo install -D -m 0644 systemd/kinolune-server.sysusers /etc/sysusers.d/kinolune-server.conf
sudo systemd-sysusers
sudo systemctl daemon-reload
sudo systemctl enable --now kinolune-server
systemctl status kinolune-server
curl -k https://localhost:8487/health
```

- Служба работает от отдельного пользователя `kinolune-server` (группы `video` и `render` для `/dev/dri`, `cdrom` для диска в приводе), данные — в `/var/lib/kinolune-server`.
- Дайте пользователю доступ на чтение к медиа: например, `sudo setfacl -R -m u:kinolune-server:rX /srv/media` (или общая группа).
- Настройки: переменные `ALPHA_MEDIA_*` в `/etc/kinolune-server/env` (например `ALPHA_MEDIA_LOG=debug`), файл конфигурации — `ExecStart=/usr/local/bin/alpha-media --config /etc/kinolune-server/server.toml` через `systemctl edit kinolune-server`. Все параметры: `alpha-media --help`.
- **Счётчик установок (SUB-030):** раз в день сервер сообщает проекту, что он установлен: система, версия и случайный номер на один день. Только в сборках с адресом бэкенда (сегодня таких нет) и только после ответа администратора на веб-странице сервера; галочка там же. Выключить без страницы: `ALPHA_MEDIA_INSTALL_COUNT=off` или `[stats] install_count = false`.
- Логи: `journalctl -u kinolune-server -f`.
- **Ключ секретов (BUG-044):** `install-server.sh` создаёт `/etc/kinolune-server/secrets.key` (`root:kinolune-server`, 0640) и drop-in `kinolune-server.service.d/secrets-key.conf` с `Environment=ALPHA_MEDIA_SECRETS_KEY_FILE=/etc/kinolune-server/secrets.key`. Копия `/var/lib/kinolune-server` без этого файла секреты не открывает; храните копию ключа отдельно. При ручной установке сделайте так же (`sudo systemctl edit kinolune-server`) или отдайте ключ как credential: `LoadCredential=secrets-key:/путь` — сервер возьмёт `$CREDENTIALS_DIRECTORY/secrets-key` сам. Без ключа сервер работает по-старому: ключ в каталоге данных, смешанный с `/etc/machine-id`. Ротация ключа подписи токенов: `sudo systemctl stop kinolune-server && sudo -u kinolune-server env ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server ALPHA_MEDIA_SECRETS_KEY_FILE=/etc/kinolune-server/secrets.key alpha-media rotate-token-key && sudo systemctl start kinolune-server`.
- Откройте в firewall 8487/tcp и 5353/udp для домашней сети (например `sudo firewall-cmd --add-service=mdns --add-port=8487/tcp --permanent`).

## launchd (macOS)

Бинарь для macOS пока собирается из исходников (`cargo build --release -p pa-server`); готовые сборки macOS и Windows — позже.

```bash
sudo install -m 0755 target/release/alpha-media /usr/local/bin/alpha-media
cp packaging/server/launchd/org.kinolune.server.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/org.kinolune.server.plist
```

Работает, пока вы вошли в систему; данные — в `~/Library/Application Support/kinolune-server`, лог — `/tmp/kinolune-server.log`. Остановить: `launchctl bootout gui/$(id -u)/org.kinolune.server`.

## Служба Windows

`alpha-media.exe` — консольная программа, службой её делает [WinSW](https://github.com/winsw/winsw) (MIT). Инструкция — в комментарии `windows/kinolune-server.xml`. Данные — в `%ProgramData%\Kinolune\server`.

## Проверки (для разработчиков)

```bash
packaging/server/test/binary-smoke.sh bin target/release/alpha-media   # /health у бинаря
packaging/server/test/binary-smoke.sh image kinolune-server             # /health у образа
packaging/server/test/systemd-smoke.sh target/release/alpha-media       # systemctl start в контейнере с systemd
packaging/server/test/install-smoke.sh debian kinolune-server-*-musl.tar.gz  # установщик: debian|ubuntu|fedora|arch
packaging/server/test/compose-update-smoke.sh kinolune-server          # обновление сервера из своего compose.yaml и ночью (SRV-035)
packaging/server/test/whole-computer-smoke.sh fedora kinolune-server    # весь компьютер, закрытая домашняя папка, обновление с alpha.3 (SRV-028)
packaging/server/test/compose-smoke.sh kinolune-server                   # docker compose up -d, /health и mDNS из соседнего контейнера
```
