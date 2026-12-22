<!-- SPDX-License-Identifier: MPL-2.0 -->
# Контракт-тесты NFS против NFS-Ganesha и ядра Linux

Общий контракт-тест-сьют `pa_vfs::contract` (ADR-0013) против двух серверов в Docker (`debian:trixie-slim`), каждый по NFSv3 и NFSv4.0:

| Сервис | NFS | MOUNT | port mapper | Сервер |
|---|---|---|---|---|
| `ganesha` | 18649 | 18648 | — | NFS-Ganesha 6, FSAL VFS |
| `kernel` | 18659 | 18658 | 18612 | `nfsd` ядра Linux — то, что стоит на NAS |

Все порты — только на `127.0.0.1`. Экспорт — `/srv/media`, у Ganesha есть второй, только с Kerberos.

```bash
core/crates/pa-vfs-nfs/tests/servers/run.sh                              # все тесты
core/crates/pa-vfs-nfs/tests/servers/run.sh -- ganesha_v4                # часть
core/crates/pa-vfs-nfs/tests/servers/run.sh -- --ignored --nocapture     # скорость чтения
```

Нужны Docker с плагином compose и cargo. Сервер ядра запускается, если в ядре есть модуль: `sudo modprobe nfsd` (в Docker Desktop — внутри его виртуальной машины). `PA_NFS_KERNEL=1` требует его, `0` — пропускает; по умолчанию без модуля проверяется только Ganesha. Контейнер `kernel` привилегированный; экспорт лежит в tmpfs, у Ganesha — в анонимном томе (tmpfs она не экспортирует). Скрипт удаляет контейнеры, сеть и том.

Что проверяется кроме контракта: символьные ссылки и `..`, номера пользователя и группы (закрытая папка видна только владельцу), папка на тысячи файлов, корень сервера и папка внутри экспорта, большие и случайные чтения, отказ экспорта с Kerberos.

Не проверяется: сервер, который пускает только с портов ниже 1024 (`secure`): Docker подменяет порт клиента. Выбор порта проверен тестом без сервера.
