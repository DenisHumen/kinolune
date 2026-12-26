<!-- SPDX-License-Identifier: MPL-2.0 -->

# Свой сервер Kinolune одной командой

Сервер Kinolune — программа для компьютера, мини-ПК или NAS, который всегда включён. Он хранит медиатеку и отдаёт её приложениям Kinolune в вашей домашней сети. Работает у вас дома, без облака и без регистрации. Свой сервер в домашней сети бесплатен.

Сервер не обязателен: Kinolune умеет читать файлы прямо из папок и с NAS (см. [«Источники»](02-sources.md)). Сервер нужен, чтобы медиатека была одна на все устройства и не сканировалась на каждом заново.

## Установка одной командой

Подходит для Linux (Debian 12+, Ubuntu 22.04+, Fedora, Arch и родственные) и для Mac с [Docker Desktop](https://www.docker.com/products/docker-desktop/). Откройте терминал на компьютере, где лежат фильмы, и вставьте:

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker
```

Без Docker, системной службой Linux:

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
```

Не знаете, что выбрать, — берите первую. Если Docker не установлен, она поставит и его: из официального репозитория Docker, с вашего согласия.

1. Скрипт напишет, что сделает, и спросит. Нажмите Enter.
2. Он напечатает адрес, QR-код и код настройки. Откройте `http://localhost:8487` на этом же компьютере или второй адрес на другом устройстве. На другом устройстве браузер один раз покажет предупреждение, страница подскажет, что нажать.
3. На странице придумайте имя и пароль, выберите папки с фильмами, наведите телефон на QR-код.
4. На телевизоре или компьютере откройте Kinolune: он найдёт сервер сам. Войдите с тем же именем и паролем.

Сервер только читает ваши фильмы, и подключиться к нему можно только из домашней сети (про Mac с Docker Desktop — [ниже](#windows-и-macos)). Если у компьютера адрес в интернете, как у арендованного сервера, скрипт подскажет, как открыть страницу.

Запускаете команду из скрипта, где некому ответить? Допишите в конец ` --yes`, иначе первая установка остановится на вопросе.

| Что сделать | Команда или место |
|---|---|
| поменять папки, добавить человека | снова откройте страницу сервера |
| показать серверу только одну папку | допишите в конец команды ` --media /путь/к/фильмам` |
| обновить | та же команда ещё раз; если новая версия не запустится, вернётся прежняя вместе с данными |
| удалить, оставив медиатеку | та же команда, и в конце ` --uninstall` |
| удалить всё | та же команда, и в конце ` --uninstall --purge` |

Если что-то не так, скрипт скажет, что именно: Docker не запущен, порт занят, папки нет. Если серверу нельзя читать папку, страница покажет команду, которая это разрешит.

Дальше — подробности для тех, кому они нужны.

## Docker

- **Docker, который поставил скрипт,** запускается вместе с компьютером и работает через `sudo`. Скрипт не добавляет вас в группу `docker`: она даёт все права root. Если хотите работать без `sudo`: `sudo usermod -aG docker $USER` и войдите в систему заново. При удалении сервера Docker остаётся.
- **Где не получится:** в WSL (Linux внутри Windows), в rootless Docker и в Docker из snap. На Synology, QNAP и Unraid сначала включите Docker в самой системе. Скрипт сам скажет, что делать.

## Linux: системная служба

Подходит для Debian, Ubuntu, Fedora, Arch и родственных систем с systemd, процессоры x86_64 и ARM64 (Raspberry Pi 4/5).

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
```

Скрипт сам поставит всё нужное, создаст системного пользователя `kinolune-server`, папку данных `/var/lib/kinolune-server` и службу, которая запускается при включении компьютера. В конце он напишет адрес сервера, код настройки и «Откройте Kinolune на телефоне или ТВ — сервер найдётся сам».

- **Код настройки.** Пока у сервера нет владельца, скрипт печатает одноразовый код вида `ABCD-EFGH-JKLM-NPQR`. Приложение спросит его, когда вы добавите сервер; первая учётная запись станет владельцем. Показать код снова: `sudo cat /var/lib/kinolune-server/setup-code.txt`.
- **Доступ к фильмам.** Серверу нужно право читать ваши папки с медиа, например: `sudo setfacl -R -m u:kinolune-server:rX /srv/media`.
- **Только домашняя сеть.** Сервер принимает подключения только из домашней сети (адреса вида 192.168.x.x, 10.x.x.x). Если включён firewalld или ufw, скрипт откроет порт 8487 и mDNS только для домашней сети. Из интернета сервер недоступен.
- **Обновить** — запустите ту же команду ещё раз. Медиатека и настройки сохранятся. Если во время обновления пропал свет, повторите команду: то, что сервер сохранил после этого, останется.
- **После неудачного обновления** файлы версии, которая не запустилась, остаются в папке данных, в `.failed-update-<дата>`: последние две-три. Их можно удалить.
- **Удалить** — та же команда, и в конце ` --uninstall`. Медиатека и настройки останутся в `/var/lib/kinolune-server` и `/etc/kinolune-server`. Если вы установите сервер снова, они вернутся. Чтобы удалить и их, закончите команду на ` --uninstall --purge`. Если внутри этих папок подключён диск или другая папка, скрипт ничего не удалит и назовёт её.
- **Видео на видеокарте:** [отдельный раздел](#ускорение-видео-видеокартой).
- **Журнал:** `journalctl -u kinolune-server -f`. **Настройки:** `/etc/kinolune-server/env`, после правки выполните `sudo systemctl restart kinolune-server`.
- **Ключ секретов.** Ключи сервера (подпись входа, ключи семьи устройств) зашифрованы ключом `/etc/kinolune-server/secrets.key`, его читает только root и сама служба сервера. Он лежит отдельно от данных: копия `/var/lib/kinolune-server` без него ничего не открывает. Храните копию ключа отдельно от резервной копии данных: без ключа устройства придётся подключать к серверу заново.

Проверка подлинности: скрипт сверяет архив с `SHA256SUMS` выпуска. Если установлен [cosign](https://docs.sigstore.dev/), скрипт проверяет и подпись `SHA256SUMS`, а без неё ничего не ставит. Без cosign скрипт прямо пишет, что подпись не проверена.

## Docker Compose

Подходит для любого Linux с Docker, в том числе для NAS (Synology, QNAP, Unraid, TrueNAS) с Container Manager или Portainer.

```bash
mkdir kinolune-server && cd kinolune-server
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
KINOLUNE_MEDIA=/путь/к/медиа docker compose up -d
```

Ключ, которым зашифрованы ключи сервера (подпись входа, ключи семьи устройств), сервер при первом запуске создаёт сам в отдельном томе `kinolune-keys`, а не в томе данных: украденная или скопированная резервная копия тома данных ничего не открывает. Сохраните копию ключа отдельно от резервных копий данных:

```bash
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
```

Если ключ потерян, устройства придётся подключать к серверу заново. Если ваша резервная копия забирает все тома Docker разом, держите ключ отдельным файлом (Docker secret) — см. `packaging/server/README.md`.

- Папку с медиа можно указать и в файле `.env` рядом с `compose.yaml`: `KINOLUNE_MEDIA=/volume1/video`.
- Сервер работает в сети хоста (`network_mode: host`), чтобы приложения находили его сами.
- **Обновить:** `docker compose pull && docker compose up -d`. **Журнал:** `docker compose logs -f`.
- **Код настройки.** При первом запуске сервер пишет в журнал (`docker compose logs kinolune-server`), что код лежит в `/var/lib/kinolune-server/setup-code.txt`. Показать код: `docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt`. Приложение спросит его, когда вы добавите сервер.
- Видеокарта в Docker пока не используется: в образе нет драйверов. Нужна она — ставьте сервер [службой](#ускорение-видео-видеокартой).
- **Сервер поставлен раньше, без ключа?** Скачайте новый `compose.yaml` и выполните `docker compose up -d`. Сервер сам создаст ключ, перешифрует им секреты и удалит старый ключ из тома данных.

## Файл настроек

Для большинства хватает страницы сервера. Файл нужен для разделов ниже.

- **Служба Linux:** создайте `/etc/kinolune-server/server.toml` и один раз подключите его:

  ```bash
  echo 'ALPHA_MEDIA_CONFIG=/etc/kinolune-server/server.toml' | sudo tee -a /etc/kinolune-server/env
  sudo systemctl restart kinolune-server
  ```

- **Docker Compose:** положите `server.toml` рядом с `compose.yaml`, добавьте в `environment` строку `ALPHA_MEDIA_CONFIG: /etc/kinolune/server.toml`, в `volumes` — строку `- ./server.toml:/etc/kinolune/server.toml:ro` и выполните `docker compose up -d`.

После каждой правки сервер нужно перезапустить: `sudo systemctl restart kinolune-server` или `docker compose restart`. Если в файле ошибка, сервер не запустится и напишет в журнал, что не так.

## Ускорение видео видеокартой

Обычно сервер отдаёт фильм как есть, и видеокарта ему не нужна. Она помогает, когда фильм приходится перекодировать на ходу: устройство не умеет его играть, вы смотрите вне дома или готовите уменьшенную копию для загрузки. Без видеокарты всё это тоже работает, но 4K загрузит процессор целиком.

При запуске сервер сам пробует все способы и берёт первый, который сработал. Какой выбран, видно в журнале:

```bash
journalctl -u kinolune-server | grep -E 'hardware test run|transcoding ready' | tail     # служба
docker compose logs kinolune-server | grep -E 'hardware test run|transcoding ready'       # Docker
```

`encoder="h264_vaapi"`, `h264_qsv` или `h264_nvenc` — работает видеокарта; `libopenh264` или `libx264` — процессор.

| Видеокарта | Служба Linux | Docker |
|---|---|---|
| **Intel** (встроенная, с 2014 года) и **AMD** | поддерживается: шаги ниже | пока нет: в образе нет драйверов. Сервер перекодирует процессором |
| **NVIDIA** | поддерживается с FFmpeg из системы и фирменным драйвером: шаги ниже | пока нет: в образе FFmpeg без NVENC |
| **Raspberry Pi и другие ARM** | определяется само, если FFmpeg системы это умеет; проверено мало | пока нет |

На настоящих видеокартах это пока почти не проверено. После перезапуска сервера посмотрите командой выше, какой `encoder` он выбрал. Если там процессор, фильмы всё равно пойдут, только нагрузка будет больше.

**Intel и AMD.** Поставьте драйверы и FFmpeg своей системы: только он умеет ими пользоваться.

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --service --with-vaapi
sudo apt install ffmpeg        # Fedora: sudo dnf install ffmpeg-free, Arch: sudo pacman -S ffmpeg
sudo systemctl restart kinolune-server
```

В Fedora `ffmpeg-free` и стандартные драйверы AMD не кодируют H.264: нужны пакеты из RPM Fusion.

**NVIDIA.** Поставьте фирменный драйвер (команда `nvidia-smi` должна показать карту) и `ffmpeg` из системы, перезапустите сервер.

Выбрать способ самому или выключить видеокарту — в [файле настроек](#файл-настроек):

```toml
[transcode]
hwaccel = "vaapi"        # auto, none, nvenc, qsv, vaapi, amf, rkmpp, v4l2m2m
max_transcodes = 2       # сколько фильмов перекодировать одновременно
```

## Доступ вне дома

По умолчанию сервер виден только в домашней сети. Есть три способа смотреть его из другого места; все бесплатные. **Не открывайте порт 8487 в интернет.**

**1. Tailscale — проще всего.** [Tailscale](https://tailscale.com/) соединяет ваши устройства в закрытую сеть. Нужна его учётная запись.

1. Поставьте Tailscale на компьютер с сервером и на телефон, войдите в одну и ту же учётную запись.
2. На компьютере с сервером один раз выполните команду: сам сервер адреса Tailscale (100.x.y.z) не пускает, а она передаёт ему подключения только из вашей закрытой сети.

   ```bash
   sudo tailscale serve --bg --tcp 8487 tcp://localhost:8487
   ```

3. В Kinolune добавьте адрес: «Настройки → Сервер → ваш сервер → Удалённый доступ → Адрес сервера вне дома»: `https://<имя или адрес из Tailscale>:8487`.

**2. Встроенное соединение Kinolune.** Приложение и сервер находят друг друга напрямую, без чужих серверов посередине.

1. Включите его в [файле настроек](#файл-настроек):

   ```toml
   [remote]
   enabled = true
   port = 41641             # любой свободный порт UDP
   ```

2. На роутере пробросьте этот порт UDP на компьютер с сервером. Сам сервер порты на роутере не открывает.
3. **Дома**, в одной сети с сервером, откройте в приложении «Настройки → Сервер → ваш сервер → Удалённый доступ» и включите его: приложение запомнит, как найти сервер снаружи. Там же укажите домашний адрес в интернете или имя DDNS.
4. «Проверить» покажет, каким путём идёт соединение.

**3. Свой ретранслятор — если прямое соединение невозможно.** Так бывает, когда провайдер не даёт отдельного адреса (CGNAT) или вы сидите в закрытой сети. Ретранслятор передаёт уже зашифрованные данные и не может их прочитать. Качество через него — до 4 Мбит/с.

- **Встроен в сервер.** Нужен проброс одного порта TCP:

  ```toml
  [remote]
  enabled = true
  relay = "builtin"

  [remote.relay_server]
  listen = "0.0.0.0:3340"
  url = "http://мой-дом.example.net:3340"     # так его видно из интернета
  ```

  В приложении выберите «Relay сервера (встроенный)».
- **На арендованном сервере** — для CGNAT, когда дома порт пробросить нельзя. Подойдёт любой [iroh-relay](https://github.com/n0-computer/iroh): `relay = "https://relay.example.net"`, в приложении — «Свой relay» и тот же адрес.

## Резервная копия

Копировать нужно две вещи и **хранить их отдельно друг от друга**: данные (медиатека, просмотренное, люди, настройки) и ключ, которым зашифрованы пароли. Сами фильмы сюда не входят.

**Служба Linux.** Сервер на минуту останавливается, чтобы база в копии была целой:

```bash
sudo systemctl stop kinolune-server
sudo tar -czf kinolune-data-$(date +%F).tar.gz --exclude=./cache -C /var/lib/kinolune-server .
sudo cp /etc/kinolune-server/secrets.key kinolune-secrets.key
sudo cp /etc/kinolune-server/env kinolune-env
sudo systemctl start kinolune-server
```

Если вы создали `server.toml`, скопируйте и его. Унесите копии на другой диск, ключ — в другое место.

**Вернуть** — на этот же или на новый компьютер. Сначала установите сервер обычной командой, той же версии, что была, или новее. Затем:

```bash
sudo systemctl stop kinolune-server
sudo find /var/lib/kinolune-server -mindepth 1 -delete
sudo tar -xzf kinolune-data-<дата>.tar.gz -C /var/lib/kinolune-server
sudo cp kinolune-env /etc/kinolune-server/env
sudo install -o root -g kinolune-server -m 0640 kinolune-secrets.key /etc/kinolune-server/secrets.key
sudo chown -R kinolune-server:kinolune-server /var/lib/kinolune-server
sudo systemctl start kinolune-server
```

Устройства подключатся сами: для них это тот же сервер.

**Docker Compose** (в папке с `compose.yaml`):

```bash
docker compose stop
docker compose cp kinolune-server:/var/lib/kinolune-server ./kinolune-data
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
docker compose start
```

Вернуть:

```bash
docker compose down --volumes        # удаляет нынешние данные сервера
docker compose create
docker compose cp ./kinolune-data/. kinolune-server:/var/lib/kinolune-server
docker compose cp ./kinolune-secrets.key kinolune-server:/var/lib/kinolune-keys/secrets.key
docker compose run --rm --user 0 --cap-add CHOWN --cap-add DAC_OVERRIDE --entrypoint chown kinolune-server \
  -R 10001:10001 /var/lib/kinolune-server /var/lib/kinolune-keys
docker compose start
```

Раз в несколько месяцев проверяйте, что копия возвращается, — например, на другом компьютере.

## Если ключи могли утечь

Если копия данных сервера попала в чужие руки, выдайте серверу новый ключ подписи входа. Все устройства выйдут, и войти придётся заново.

- Linux:

  ```bash
  sudo systemctl stop kinolune-server
  sudo -u kinolune-server env ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server \
    ALPHA_MEDIA_SECRETS_KEY_FILE=/etc/kinolune-server/secrets.key alpha-media rotate-token-key
  sudo systemctl start kinolune-server
  ```

- Docker: `docker compose stop && docker compose run --rm kinolune-server rotate-token-key && docker compose start`.

## Windows и macOS

На Mac используйте команду выше с Docker Desktop. Приложения не находят такой сервер сами: отсканируйте QR-код или введите адрес со страницы сервера. Не пробрасывайте порт сервера на роутере: в Docker Desktop сервер не отличает домашнюю сеть от интернета.

На Windows сервер ставится вручную как служба, см. [инструкцию](../../packaging/server/README.md).
