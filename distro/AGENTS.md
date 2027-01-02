<!-- SPDX-License-Identifier: MPL-2.0 -->

# AGENTS.md — `distro/` (NAS-ОС)

Общие правила — в корневом [AGENTS.md](../AGENTS.md). Подробности — [distro/README.md](README.md), решения — ADR-0010. По ADR-0011 NAS-ОС идёт после релиза 0.1 клиентов.

- **Что здесь:** image-based ОС на bootc: `Containerfile`, `packages.txt`, `rootfs/`, скрипты в `scripts/`, VM-тест в `tests/`; издание Desktop — `desktop/` (DIST-042). Владелец — workstream DIST.
- **Нужно:** docker (пользователь в группе `docker`) или rootful podman; для VM-тестов — `qemu-system-x86_64`, OVMF (для `vm-install.sh`), `/dev/kvm`, `ssh`, `python3`, ~6–10 GB диска. sudo на хосте не нужен. Нет QEMU на машине — его можно держать в контейнере и передать префикс `QEMU_EXEC="docker exec <контейнер>"` (контейнер с `--network host --pid host --device /dev/kvm`, от своего пользователя, с теми же путями). Сборка образа теперь собирает и медиасервер с FFmpeg (DIST-019): первый раз дольше, параллельность — `MEDIA_JOBS`. Podman, в отличие от docker, не ходит в локальный реестр тестов по HTTP: нужен `insecure = true` для `localhost:5000` в `/etc/containers/registries.conf.d/`. На ядре 6.6 (WSL2, Docker Desktop) не монтируется XFS нового `mkfs.xfs`: `make-disk.sh` там нужен `mkfs.xfs -c options=/usr/share/xfsprogs/mkfs/lts_6.6.conf`.

## Сборка и тесты (из корня репозитория)

```bash
distro/scripts/build-image.sh localhost/alpha-os:dev   # сборка образа + bootc container lint
distro/tests/branding.sh localhost/alpha-os:dev        # брендинг Kinolune OS в образе, fastfetch (DIST-003)
distro/tests/rescue-login.sh                           # BUG-381: вход в режим восстановления, настоящие systemd, sulogin и su в контейнере, ~2 мин; с аргументом — на готовом образе
distro/scripts/build-image.sh --desktop                # издание Desktop (DIST-042), см. distro/desktop/README.md
distro/desktop/tests/session-test.sh                   # правила сеанса Desktop, секунды, без VM
distro/desktop/tests/panel-shots.sh --out shots        # DSN-078: панель Desktop в настоящей Plasma, снимки, ~20 с, без VM; сначала --image ГОТОВЫЙ_ОБРАЗ
distro/desktop/tests/panel-shots.sh --build            # DSN-079: C++ часть панели (distro/desktop/panel), ~1 мин, до снимков и после каждой её правки
distro/desktop/tests/panel-test.sh                     # DSN-078/079: блоки, виды, сломанные части, Breeze в настоящей Plasma, ~4–6 мин, без VM
distro/desktop/tests/panel-state-test.sh               # DSN-078: звук, сеть с паролем, Bluetooth, трей, уведомления, Кинорежим и KWrite, ~2–3 мин, без VM
distro/desktop/tests/panel-guard-test.sh               # DSN-079: когда панель возвращается к панели KDE, секунда
distro/desktop/tests/start-sound-test.sh               # звук при включении Desktop (DIST-045), секунды, ничего не слышно
(cd distro/welcome && cargo test -p kinolune-welcome)     # приветствие Desktop (DIST-061): шаги, тексты, окно через дерево доступности
distro/welcome/tests/flatpak-test.sh                   # приветствие ставит настоящую программу через libflatpak из своего репозитория, без root
(cd distro/server-setup && cargo test --workspace)     # «Настройка сервера» Desktop (DIST-062), см. distro/server-setup/README.md
distro/desktop/tests/server-switch-container.sh        # DIST-062: сервер внутри Desktop выключен, включён, выключен, обрывы питания; настоящий systemd в контейнере, ~2 мин
distro/tests/vm-start-sound.sh desktop                 # ~40 мин: звук при включении в QEMU, запись в файл и сдвиг относительно картинки (DIST-045)
distro/tests/vm-desktop.sh                             # ~90 мин: Desktop с экраном: режим ТВ, переключение, падения, вход, обновление, три сломанных обновления
distro/tests/vm-switch-rollback.sh                     # ~10 мин: switch → rollback → upgrade → digest-пин
distro/tests/boot-splash.sh IMAGE                      # DIST-043: заставка в образе (тема, initramfs, параметры ядра), минута, без VM
distro/tests/update-screen-test.sh                     # DIST-043: полоса и слова обновления на заглушках, секунды
distro/tests/vm-boot-screen.sh desktop                 # ~25 мин: съёмка экрана от включения (desktop или server), время загрузки
distro/tests/move-nightly.sh                           # CI-022: когда :nightly переезжает и когда остаётся, свой реестр в контейнере, минута
distro/tests/vm-greenboot.sh                           # ~30 мин: проверки greenboot и автооткат плохого обновления (DIST-011)
distro/tests/vm-os-update.sh                           # ~15 мин: обновление и откат ОС через API медиасервера (DIST-035, DIST-019)
(cd distro/admin && go vet ./... && go test -race ./...) # alpha-admin: нужен dbus-daemon (иначе D-Bus-тесты пропускаются)
distro/admin/tests/pam-container.sh                    # alpha-admin с настоящим PAM в контейнере Fedora
distro/admin/tests/samba-container.sh                  # DIST-018: alpha-admin-priv + smbd + smbclient в контейнере Fedora
distro/admin/tests/folders-container.sh                # DIST-047: общие папки на хранилищах (права двух человек, корзина, версии, перенос с обрывом, удаление) на настоящих btrfs, systemd и Samba, ~4 мин
distro/admin/tests/pools-container.sh                  # DIST-046: изменение, отключение, подключение и удаление хранилища на настоящих btrfs и systemd, с обрывом работы, ~8 мин
distro/admin/tests/pools-container.sh crypt            # DIST-063: зашифрованные хранилища, настоящие LUKS и crypttab: перезапуск, смерть и замена диска, чужой компьютер, ~5 мин
distro/admin/tests/backup-container.sh                 # 15–40 мин: версии файлов и резервные копии на настоящих btrfs, restic, S3 и Samba, без VM (DIST-027)
distro/admin/tests/vm-backup-e2e.sh                    # ~25 мин: «Предыдущие версии» по SMB, копии на диск и в S3, восстановление на чистой VM (DIST-027; нужен smbclient)
distro/admin/tests/replace-container.sh                # BUG-396: замена диска в зеркале на настоящем btrfs под systemd, обрыв, смерть второго диска, ~3 мин; FULL=1 — ещё и полное зеркало (BUG-420), 40 ГБ на диске
distro/admin/tests/lost-disk-container.sh              # BUG-421: зеркало запускается без одного диска, 20 раз подряд, ~3 мин
distro/admin/tests/address-container.sh                # DIST-039: смена адреса, настоящие NetworkManager и systemd-resolved в контейнере, ~4 мин
distro/admin/tests/vm-admin-e2e.sh                     # ~20 мин: alpha-admin в QEMU против настоящих systemd/NM/firewalld/UDisks2/logind, Samba по SMB снаружи VM (нужен smbclient)
(cd distro/console && go vet ./... && go test -race ./...) # kinolune-console: экраны и сценарии на поддельном API (DIST-039)
distro/console/tests/container-e2e.sh                  # kinolune-console в псевдотерминале и демо-сервер (Go, python3, dbus-daemon)
distro/console/tests/screen-container.sh                 # DIST-039: экран сервера — управление и обычный вход по очереди, systemd в контейнере, ~4 мин
distro/console/tests/vm-console-e2e.sh                 # ~30 мин: kinolune-console в QEMU по SSH и на tty1
distro/tests/vm-install.sh                             # ~25 мин: установщик по файлу ответов (OVMF, NVMe), затем снапшот и откат /var (DIST-010)
VM_SECURE_BOOT=1 VM_TPM=1 VM_HDDS=3 distro/tests/vm-install.sh  # как в CI (DIST-008): Secure Boot, swtpm, 3 HDD
distro/scripts/build-iso.sh                            # ~30 мин: ISO установщика (DIST-007), размер < 1.9 GiB
distro/scripts/build-iso.sh --desktop                  # то же для издания Desktop (DIST-042), ISO больше 2 GiB
distro/tests/iso-boot.sh distro/.work/iso/kinolune-os-*.iso  # ~7 мин: ISO в QEMU/OVMF: TUI, текстовое меню, пробная установка через TUI
EDITION=desktop INSTALL=web START=tv SSH_KEY=distro/.work/vm_key.pub distro/tests/iso-boot.sh ISO  # ~5 мин: установка Desktop (DIST-042); затем INSTALLED=distro/.work/iso/iso-boot/target.raw distro/tests/vm-desktop.sh
distro/tests/vm-iso-update.py --iso X.iso            # ~2 ч: готовый ISO: установка, обновления, обрывы питания и сети, полный диск, откаты (DIST-044); в CI — os-readiness
distro/tests/wifi-hwsim-vm.sh FEDORA_CLOUD.qcow2 nm_probe  # ~10 мин: Wi-Fi приложения в VM с mac80211_hwsim (DIST-032)
shellcheck distro/scripts/*.sh distro/tests/*.sh       # если установлен
just distro::installer-test                            # Go: установщик и TUI (DIST-004…006; эталоны экранов: go test ./internal/tui -update)
just distro::installer-tui-demo                        # TUI на снимке дисков, пробный запуск (без root)
just distro::updated-test                              # Go: агент обновлений alpha-updated на fake bootc (DIST-009)
```

Локальные артефакты (диски, ключи SSH, логи) — в `distro/.work/`, он в `.gitignore`.

## Правила области

- В каждом скрипте и конфиге SPDX-заголовок (`# SPDX-License-Identifier: MPL-2.0`).
- Базовый образ — по digest; пакеты RPM Fusion и NVIDIA — только по задачам LEGAL-010 и DIST.
- Без бренда и логотипов Fedora: имя Kinolune OS, формулировка «based on Fedora Linux»; что сознательно остаётся «fedora» — в README, раздел «Брендинг» (DIST-003). После правки `design/brand` — `distro/branding/sync-assets.sh`.
- Ключи подписи образа (cosign) — только в CI-окружении, см. [docs/dev/secrets.md](../docs/dev/secrets.md).
