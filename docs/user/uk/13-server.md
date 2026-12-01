<!-- SPDX-License-Identifier: MPL-2.0 -->

# Власний сервер Kinolune однією командою

Сервер Kinolune — програма для комп'ютера, міні-ПК або NAS, який завжди увімкнений. Він зберігає медіатеку й віддає її застосункам Kinolune у вашій домашній мережі. Працює у вас удома, без хмари й без реєстрації. Власний сервер у домашній мережі безкоштовний.

Сервер не обов'язковий: Kinolune вміє читати файли просто з папок і з NAS (див. «Джерела»). Сервер потрібен, щоб медіатека була одна на всі пристрої й не сканувалася на кожному наново.

## Linux: одна команда

Для Debian, Ubuntu, Fedora, Arch і споріднених систем із systemd, процесори x86_64 та ARM64 (Raspberry Pi 4/5).

```bash
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh
```

Скрипт сам установить усе потрібне, створить системного користувача `kinolune-server`, папку даних `/var/lib/kinolune-server` і службу, яка запускається під час увімкнення комп'ютера. Наприкінці він напише адресу сервера і «Відкрийте Kinolune на телефоні або ТБ — сервер знайдеться сам».

- **Доступ до фільмів.** Серверу потрібне право читати ваші папки з медіа, наприклад: `sudo setfacl -R -m u:kinolune-server:rX /srv/media`.
- **Лише домашня мережа.** Сервер приймає підключення тільки з домашньої мережі (адреси на кшталт 192.168.x.x, 10.x.x.x). Якщо увімкнено firewalld або ufw, скрипт відкриє порт 8487 і mDNS лише для домашньої мережі. З інтернету сервер недоступний.
- **Оновити** — запустіть ту саму команду ще раз. Медіатека й налаштування збережуться.
- **Видалити** — `curl -fsSL …/install-server.sh | sudo sh -s -- --uninstall`. Медіатека й налаштування лишаться в `/var/lib/kinolune-server` і `/etc/kinolune-server`. Якщо ви встановите сервер знову, вони повернуться. Щоб видалити й їх, додайте `--purge --yes`.
- **Апаратне відео Intel/AMD:** додайте `--with-vaapi`, і скрипт установить драйвери VA-API.
- **Журнал:** `journalctl -u kinolune-server -f`. **Налаштування:** `/etc/kinolune-server/env`, після зміни виконайте `sudo systemctl restart kinolune-server`.

Перевірка справжності: скрипт звіряє архів із `SHA256SUMS` випуску. Якщо встановлено [cosign](https://docs.sigstore.dev/), скрипт перевіряє й підпис `SHA256SUMS`.

## Docker: одна команда

Для будь-якого Linux із Docker, зокрема для NAS (Synology, QNAP, Unraid, TrueNAS) з Container Manager або Portainer.

```bash
mkdir kinolune-server && cd kinolune-server
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
KINOLUNE_MEDIA=/шлях/до/медіа docker compose up -d
```

- Папку з медіа можна вказати й у файлі `.env` поруч із `compose.yaml`: `KINOLUNE_MEDIA=/volume1/video`.
- Сервер працює в мережі хоста (`network_mode: host`), щоб застосунки знаходили його самі.
- **Оновити:** `docker compose pull && docker compose up -d`. **Журнал і код налаштування:** `docker compose logs -f`.
- Апаратне відео (`/dev/dri`) типово вимкнене. Щоб увімкнути, розкоментуйте блок `devices` у `compose.yaml`.

## Підключення

Відкрийте Kinolune на телефоні, комп'ютері або ТБ у тій самій мережі. Застосунок знайде сервер сам через mDNS. Якщо сервер не знайшовся, введіть адресу, яку надрукував скрипт (`https://192.168.1.10:8487`).

## Windows і macOS

Поки що сервер на Windows і macOS ставиться вручну як служба, див. [інструкцію](../../packaging/server/README.md). Інсталятор для цих систем з'явиться пізніше.
