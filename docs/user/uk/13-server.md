<!-- SPDX-License-Identifier: MPL-2.0 -->

# Власний сервер Kinolune однією командою

Сервер Kinolune — програма для комп'ютера, міні-ПК або NAS, який завжди увімкнений. Він зберігає медіатеку й віддає її застосункам Kinolune у вашій домашній мережі. Працює у вас удома, без хмари й без реєстрації. Власний сервер у домашній мережі безкоштовний.

Сервер не обов'язковий: Kinolune вміє читати файли просто з папок і з NAS (див. «Джерела»). Сервер потрібен, щоб медіатека була одна на всі пристрої й не сканувалася на кожному наново.

## Linux: одна команда

Для Debian, Ubuntu, Fedora, Arch і споріднених систем із systemd, процесори x86_64 та ARM64 (Raspberry Pi 4/5).

```bash
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh
```

Скрипт сам установить усе потрібне, створить системного користувача `kinolune-server`, папку даних `/var/lib/kinolune-server` і службу, яка запускається під час увімкнення комп'ютера. Наприкінці він напише адресу сервера, код налаштування і «Відкрийте Kinolune на телефоні або ТБ — сервер знайдеться сам».

- **Код налаштування.** Поки сервер не має власника, скрипт друкує одноразовий код вигляду `ABCD-EFGH-JKLM-NPQR`. Застосунок спитає його, коли ви додасте сервер; перший обліковий запис стане власником. Показати код знову: `sudo cat /var/lib/kinolune-server/setup-code.txt`.
- **Доступ до фільмів.** Серверу потрібне право читати ваші папки з медіа, наприклад: `sudo setfacl -R -m u:kinolune-server:rX /srv/media`.
- **Лише домашня мережа.** Сервер приймає підключення тільки з домашньої мережі (адреси на кшталт 192.168.x.x, 10.x.x.x). Якщо увімкнено firewalld або ufw, скрипт відкриє порт 8487 і mDNS лише для домашньої мережі. З інтернету сервер недоступний.
- **Оновити** — запустіть ту саму команду ще раз. Медіатека й налаштування збережуться.
- **Видалити** — `curl -fsSL …/install-server.sh | sudo sh -s -- --uninstall`. Медіатека й налаштування лишаться в `/var/lib/kinolune-server` і `/etc/kinolune-server`. Якщо ви встановите сервер знову, вони повернуться. Щоб видалити й їх, додайте `--purge --yes`.
- **Апаратне відео Intel/AMD:** додайте `--with-vaapi`, і скрипт установить драйвери VA-API.
- **Журнал:** `journalctl -u kinolune-server -f`. **Налаштування:** `/etc/kinolune-server/env`, після зміни виконайте `sudo systemctl restart kinolune-server`.
- **Ключ секретів.** Ключі сервера (підпис входу, ключі родини пристроїв) зашифровані ключем `/etc/kinolune-server/secrets.key`, його читає лише root і сама служба сервера. Він лежить окремо від даних: копія `/var/lib/kinolune-server` без нього нічого не відкриває. Зберігайте копію ключа окремо від резервної копії даних: без ключа пристрої доведеться підключати до сервера заново.

Перевірка справжності: скрипт звіряє архів із `SHA256SUMS` випуску. Якщо встановлено [cosign](https://docs.sigstore.dev/), скрипт перевіряє й підпис `SHA256SUMS`.

## Docker: одна команда

Для будь-якого Linux із Docker, зокрема для NAS (Synology, QNAP, Unraid, TrueNAS) з Container Manager або Portainer.

```bash
mkdir kinolune-server && cd kinolune-server
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
KINOLUNE_MEDIA=/шлях/до/медіа docker compose up -d
```

Ключ, яким зашифровано ключі сервера (підпис входу, ключі родини пристроїв), сервер під час першого запуску створює сам в окремому томі `kinolune-keys`, а не в томі даних: вкрадена чи скопійована резервна копія тому даних нічого не відкриває. Збережіть копію ключа окремо від резервних копій даних:

```bash
docker compose cp kinolune-server:/var/lib/kinolune-keys/secrets.key ./kinolune-secrets.key
```

Якщо ключ втрачено, пристрої доведеться під'єднувати до сервера заново. Якщо ваша резервна копія забирає всі томи Docker разом, тримайте ключ окремим файлом (Docker secret) — див. `packaging/server/README.md`.

- Папку з медіа можна вказати й у файлі `.env` поруч із `compose.yaml`: `KINOLUNE_MEDIA=/volume1/video`.
- Сервер працює в мережі хоста (`network_mode: host`), щоб застосунки знаходили його самі.
- **Оновити:** `docker compose pull && docker compose up -d`. **Журнал:** `docker compose logs -f`.
- **Код налаштування.** Під час першого запуску сервер пише в журнал (`docker compose logs kinolune-server`), що код лежить у `/var/lib/kinolune-server/setup-code.txt`. Показати код: `docker compose exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt`. Застосунок спитає його, коли ви додасте сервер.
- Апаратне відео (`/dev/dri`) типово вимкнене. Щоб увімкнути, розкоментуйте блок `devices` у `compose.yaml`.
- **Сервер установлено раніше, без ключа?** Завантажте новий `compose.yaml` і виконайте `docker compose up -d`. Сервер сам створить ключ, перешифрує ним секрети й видалить старий ключ із тому даних.

## Якщо ключі могли витекти

Якщо копія даних сервера потрапила в чужі руки, видайте серверу новий ключ підпису входу. Усі пристрої вийдуть, і ввійти доведеться знову.

- Linux:

  ```bash
  sudo systemctl stop kinolune-server
  sudo -u kinolune-server env ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server \
    ALPHA_MEDIA_SECRETS_KEY_FILE=/etc/kinolune-server/secrets.key alpha-media rotate-token-key
  sudo systemctl start kinolune-server
  ```

- Docker: `docker compose stop && docker compose run --rm kinolune-server rotate-token-key && docker compose start`.

## Підключення

Відкрийте Kinolune на телефоні, комп'ютері або ТБ у тій самій мережі. Застосунок знайде сервер сам через mDNS. Якщо сервер не знайшовся, введіть адресу, яку надрукував скрипт (`https://192.168.1.10:8487`). Новий сервер застосунок запропонує налаштувати: введіть код налаштування і створіть обліковий запис власника.

## Windows і macOS

Поки що сервер на Windows і macOS ставиться вручну як служба, див. [інструкцію](../../packaging/server/README.md). Інсталятор для цих систем з'явиться пізніше.
