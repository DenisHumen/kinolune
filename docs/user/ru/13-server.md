<!-- SPDX-License-Identifier: MPL-2.0 -->

# Свой сервер Kinolune одной командой

Сервер Kinolune — программа для компьютера, мини-ПК или NAS, который всегда включён. Он хранит медиатеку и отдаёт её приложениям Kinolune в вашей домашней сети. Работает у вас дома, без облака и без регистрации. Свой сервер в домашней сети бесплатен.

Сервер не обязателен: Kinolune умеет читать файлы прямо из папок и с NAS (см. [«Источники»](02-sources.md)). Сервер нужен, чтобы медиатека была одна на все устройства и не сканировалась на каждом заново.

## Linux: одна команда

Подходит для Debian, Ubuntu, Fedora, Arch и родственных систем с systemd, процессоры x86_64 и ARM64 (Raspberry Pi 4/5).

```bash
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh
```

Скрипт сам поставит всё нужное, создаст системного пользователя `kinolune-server`, папку данных `/var/lib/kinolune-server` и службу, которая запускается при включении компьютера. В конце он напишет адрес сервера, код настройки и «Откройте Kinolune на телефоне или ТВ — сервер найдётся сам».

- **Код настройки.** Пока у сервера нет владельца, скрипт печатает одноразовый код вида `ABCD-EFGH-JKLM-NPQR`. Приложение спросит его, когда вы добавите сервер; первая учётная запись станет владельцем. Показать код снова: `sudo cat /var/lib/kinolune-server/setup-code.txt`.
- **Доступ к фильмам.** Серверу нужно право читать ваши папки с медиа, например: `sudo setfacl -R -m u:kinolune-server:rX /srv/media`.
- **Только домашняя сеть.** Сервер принимает подключения только из домашней сети (адреса вида 192.168.x.x, 10.x.x.x). Если включён firewalld или ufw, скрипт откроет порт 8487 и mDNS только для домашней сети. Из интернета сервер недоступен.
- **Обновить** — запустите ту же команду ещё раз. Медиатека и настройки сохранятся.
- **Удалить** — `curl -fsSL …/install-server.sh | sudo sh -s -- --uninstall`. Медиатека и настройки останутся в `/var/lib/kinolune-server` и `/etc/kinolune-server`. Если вы установите сервер снова, они вернутся. Чтобы удалить и их, добавьте `--purge --yes`.
- **Аппаратное видео Intel/AMD:** добавьте `--with-vaapi`, и скрипт поставит драйверы VA-API.
- **Журнал:** `journalctl -u kinolune-server -f`. **Настройки:** `/etc/kinolune-server/env`, после правки выполните `sudo systemctl restart kinolune-server`.
- **Ключ секретов.** Ключи сервера (подпись входа, ключи семьи устройств) зашифрованы ключом `/etc/kinolune-server/secrets.key`, его читает только root и сама служба сервера. Он лежит отдельно от данных: копия `/var/lib/kinolune-server` без него ничего не открывает. Храните копию ключа отдельно от резервной копии данных: без ключа устройства придётся подключать к серверу заново.

Проверка подлинности: скрипт сверяет архив с `SHA256SUMS` выпуска. Если установлен [cosign](https://docs.sigstore.dev/), скрипт проверяет и подпись `SHA256SUMS`.

## Docker: одна команда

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
- Аппаратное видео (`/dev/dri`) по умолчанию выключено. Чтобы включить, раскомментируйте блок `devices` в `compose.yaml`.
- **Сервер поставлен раньше, без ключа?** Скачайте новый `compose.yaml` и выполните `docker compose up -d`. Сервер сам создаст ключ, перешифрует им секреты и удалит старый ключ из тома данных.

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

## Подключение

Откройте Kinolune на телефоне, компьютере или ТВ в той же сети. Приложение найдёт сервер само по mDNS. Если сервер не нашёлся, введите адрес, который напечатал скрипт (`https://192.168.1.10:8487`). Новый сервер приложение предложит настроить: введите код настройки и создайте учётную запись владельца.

## Windows и macOS

Сейчас сервер на Windows и macOS ставится вручную как служба, см. [инструкцию](../../packaging/server/README.md). Установщик для этих систем появится позже.
