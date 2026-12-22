<!-- SPDX-License-Identifier: MPL-2.0 -->

# Сетевые интеграционные тесты (CI-012)

Общий контракт-тест-сьют `pa_vfs::contract` (ADR-0013) запускается против настоящих серверов в
одноразовых контейнерах Docker. Каждый бэкенд прогоняется на чистой сети и на испорченной:
`tc netem` на исходящем трафике каждого контейнера-сервера.

| Бэкенд | Серверы | Скрипт бэкенда |
|---|---|---|
| `smb` | Samba: SMB 3.1.1 и 2.0.2, обязательная подпись, шифрование SMB3 | [`pa-vfs-smb/tests/servers`](../../../core/crates/pa-vfs-smb/tests/servers/README.md) |
| `webdav` | nginx + dav-ext, Apache mod_dav, `rclone serve webdav`, Nextcloud | [`pa-vfs-webdav/tests/servers`](../../../core/crates/pa-vfs-webdav/tests/servers/README.md) |
| `sftp` | OpenSSH (ключи ed25519, ECDSA с паролем, RSA; пароль) | [`pa-vfs-sftp/tests/servers`](../../../core/crates/pa-vfs-sftp/tests/servers/README.md) |
| `ftp` | vsftpd: FTP, явный и неявный FTPS | [`pa-vfs-ftp/tests/servers`](../../../core/crates/pa-vfs-ftp/tests/servers/README.md) |
| `nfs` | NFS-Ganesha и `nfsd` ядра Linux (если загружен модуль), NFSv3 и v4 | [`pa-vfs-nfs/tests/servers`](../../../core/crates/pa-vfs-nfs/tests/servers/README.md) |

Новый бэкенд — свой `tests/servers/run.sh` по образцу
остальных (вызывает `netem.sh` перед тестами), строка в `run.sh` здесь и в матрице workflow.

## Запуск

Нужны Docker с плагином compose, cargo, curl и openssl.

```bash
tools/qa/net-integration/run.sh ftp                       # чистая сеть
tools/qa/net-integration/run.sh --network bad smb         # испорченная сеть
tools/qa/net-integration/run.sh sftp -- --test-threads=1  # аргументы cargo test
```

| Профиль | netem | Что моделирует |
|---|---|---|
| `clean` | — | LAN |
| `wifi` | `delay 30ms 5ms loss 1%` | домашний Wi-Fi |
| `bad` | `delay 120ms 30ms loss 3% rate 8mbit` | слабый канал далеко от роутера |

`netem.sh` не меняет образы серверов: короткоживущий контейнер `<контейнер>-netem` входит в
сетевое пространство имён сервера (`--network container:…`, `NET_ADMIN`) и ставит qdisc на его
`eth0` уже после того, как сервер готов. Интерфейсы хоста не трогаются; модуль `sch_netem`
должен быть загружен (`sudo modprobe sch_netem`). Ограничивается направление сервер → клиент —
то, по которому идут данные при чтении.

Проекты compose называются `pa-test-net-<бэкенд>-<профиль>` (или `PA_COMPOSE_PROJECT`).
Порты у бэкендов фиксированные, поэтому на одной машине — один прогон бэкенда за раз. Если
диапазон пассивных портов FTP занят, его можно сдвинуть: `PA_FTP_PASV_IMPLICIT=18820-18859`
(также `PA_FTP_PASV_PLAIN`, `PA_FTP_PASV_EXPLICIT`).

Не входят в прогон: замеры скорости SMB (`stream_bench`, `stream_wifi_netem_80_mbit`) — цели
NET-003/NET-021 в Мбит/с меряются на сервере сборки через `bench.sh`, общий раннер для них слишком
шумный. На испорченной сети пропускается и `stream_lan` (192 МиБ на 8 Мбит/с — минуты).

## CI

`.github/workflows/net-integration.yml`: матрица «5 бэкендов × сеть `clean`/`bad`», только на
раннерах GitHub (не на своём self-hosted: тесты запускают контейнеры с `NET_ADMIN`), без
секретов. Запускается на PR, который меняет крейты сетевых бэкендов, их серверы, сборку libsmb2
или сам набор; после слияния — с тем же фильтром; каждую ночь и вручную
(`gh workflow run net-integration.yml --ref <ветка>`). Слияние не блокирует.
