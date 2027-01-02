# distro/ — NAS-ОС project_alpha (прототип, фаза 0)

Неизменяемая (image-based) ОС для NAS и медиасервера на базе bootc. Вся ОС описана одним `Containerfile` и поставляется как OCI-образ; обновления атомарные, с откатом (`bootc upgrade` / `bootc rollback`). Решения фазы 0 — в [ADR-0010](../docs/adr/0010-nas-os-phase0.md), исследование — [05](../docs/research/05-nas-linux-distro.md).

> Основано на Fedora Linux. Имя ОС ещё не выбрано (DEC-004); рабочее имя образа — `alpha-os`.

## Структура

| Путь | Что |
|---|---|
| `Containerfile` | образ ОС: `FROM ghcr.io/denishumen/fedora-bootc:45@sha256:…` (пин по digest из нашего зеркала, см. ниже), пакеты, сервисы, firewall, `bootc container lint` |
| `desktop/` | издание Desktop (DIST-042): Plasma, режим ТВ и переключение между ними; цель `desktop` того же `Containerfile`, см. [desktop/README.md](desktop/README.md) |
| `packages.txt` | пакеты поверх базы (Samba, wsdd, Avahi, firewalld, smartmontools, mdadm, btrfs-progs, greenboot, Cockpit) |
| `rootfs/` | файлы, копируемые в образ: юниты наших сервисов, preset, `tmpfiles.d`, `smb.conf` и сгенерированный по умолчанию `smb.conf.d/kinolune.conf`, `sshd_config.d`, `file_contexts.local` |
| `scripts/build-image.sh` | сборка образа (`podman`, если есть, иначе `docker`) |
| `scripts/make-disk.sh` | загрузочный raw-диск через `bootc install to-disk --via-loopback` в привилегированном контейнере |
| `scripts/ci-build.sh`, `ci-sbom.sh`, `sign-image.sh` | сборка в CI (build → rechunk → lint), SBOM (syft), подпись cosign |
| `keys/` | публичный ключ cosign `alpha-os.pub` (кладёт владелец, см. ниже) |
| `tests/signature-policy.sh` | DIST-002: устройство отклоняет неподписанный образ |
| `tests/branding.sh` | DIST-003: брендинг Kinolune OS в собранном образе (os-release, нет бренда Fedora, логотип в `fastfetch`); также: `/boot` без автомонтирования (BUG-310), вход в режим восстановления (BUG-381), правило SELinux для `chpasswd` (BUG-382) |
| `tests/rescue-login.sh`, `tests/rescue_login.py` | BUG-381: режим восстановления — администратор входит своим паролем, остальные нет; настоящие systemd, sulogin, su и PAM в контейнере, без аргумента на базовом образе, с аргументом на готовом |
| `tests/recovery-screen.sh`, `tests/vm-recovery.sh` | DIST-039: экран восстановления — причина, действия, возврат на прежнюю версию через 30 секунд один раз; первый в контейнере по снимкам экрана, второй при настоящей загрузке в QEMU |
| `branding/` | генератор логотипа для `fastfetch` из знака Kinolune и синхронизация ассетов бренда в `rootfs/` |
| `scripts/run-vm.sh` | запуск диска в QEMU/KVM (2 vCPU, 3 GiB, SSH на `127.0.0.1:22522`, `VM_UEFI=1` для OVMF) |
| `admin/` | `alpha-admin` (Go): бэкенд админки — вход пользователями ОС, REST поверх D-Bus, прокси к `alpha-updated`, самоподписанный TLS (DIST-013), см. [admin/README.md](admin/README.md) |
| `console/` | `kinolune-console` (Go): управление сервером с его экрана, по SSH и последовательному порту через тот же API (DIST-039), см. [console/README.md](console/README.md) |
| `i18n/` | тексты веб-управления и терминала, по файлу на язык |
| `installer/` | `alpha-installer` (Go): пока только обнаружение дисков (DIST-004), см. [installer/README.md](installer/README.md) |
| `updated/` | `alpha-updated` (Go): агент обновлений — check, download-only, apply, rollback через bootc, API на unix-сокете, окно обслуживания (DIST-009), см. [updated/README.md](updated/README.md) |
| `installer/` | `alpha-installer` (Go): обнаружение дисков (DIST-004), установка по файлу ответов (DIST-005), полноэкранный установщик `alpha-installer tui` на Bubble Tea (DIST-006), см. [installer/README.md](installer/README.md) |
| `installer/Containerfile`, `installer/live/` | DIST-007: live-окружение установщика для ISO (TUI DIST-006 на tty1 и последовательной консоли, текстовое меню — запасной путь, `iso.yaml` для image-builder, dracut `dmsquash-live`) |
| `scripts/build-iso.sh` | DIST-007: ISO установщика — образ ОС + live-образ → `image-builder … generic-iso` с офлайн-payload, проверка размера < 1.9 GiB; `--desktop` — носитель издания Desktop (DIST-042) |
| `tests/iso-boot.sh` | DIST-007: загрузка ISO в QEMU/OVMF до установщика (TUI, затем текстовое меню), проверки на последовательной консоли, пробная установка через все экраны TUI |
| `tests/build-iso-helper.sh` | DIST-007: `build-iso.sh` на фейковом движке контейнеров — helper, оставленный `KEEP=1`, переиспользуется только с теми же монтированиями, с другим `OUT_DIR` пересоздаётся (секунды, без контейнеров) |
| `tests/vm-switch-rollback.sh` | сценарий фазы 0: switch → rollback → upgrade → rollback → digest-пин и возврат на тег |
| `tests/vm-greenboot.sh` | DIST-011: обновление N-1 → N проходит проверки greenboot; плохое обновление (медиасервер не стартует) три раза не проходит их, система сама возвращается на прошлую версию, остаётся на ней после ещё одной перезагрузки, диагностика сохранена. В CI — job `vm-greenboot` в `distro.yml` (ночью, на main, вручную) |
| `tests/vm-desktop.sh`, `tests/vm_screen.py` | DIST-042: издание Desktop в QEMU с виртуальным экраном — вход в режим ТВ, переключение, падения, пароли, пульт по CEC, обновление и откат, загрузка без экрана, автооткат. В CI — job `vm-desktop` (ночью, на main, вручную) |
| `tests/boot-splash.sh`, `tests/update-screen-test.sh`, `tests/vm-boot-screen.sh` | DIST-043: заставка — проверка образа без VM; слова и полоса обновления на заглушках; съёмка экрана в QEMU от включения, время загрузки с заставкой и без неё |
| `tests/vm-start-sound.sh`, `tests/vm_sound.py` | DIST-045: звук при включении — запись виртуальной звуковой карты в файл, сравнение с картинкой, тишина и время загрузки; Server молчит |
| `branding/plymouth/kinolune/` | DIST-043: тема загрузки (Plymouth), картинки рисует `design/scripts/boot-moon-build.mjs` |
| `tests/vm-os-update.sh` | DIST-035, DIST-019: установленная система с v1; первый администратор медиасервера; через `/api/v1/system/update` — проверка видит v2, «установить» перезагружает в v2, «откатить» — обратно в v1 |
| `tests/vm-install.sh` | DIST-005, DIST-008: установка `alpha-installer` по файлу ответов на виртуальный NVMe (UEFI), загрузка установленной системы, проверки по SSH (`bootc status`, `/health` медиасервера и `/healthz` админки, `smbclient`), `bootc upgrade --check` против реестра. `VM_SECURE_BOOT=1` — OVMF с Secure Boot и ключами Microsoft, `VM_TPM=1` — TPM 2.0 из swtpm, `VM_HDDS=3` — три пустых SATA-диска рядом с NVMe (установщик их не трогает). В CI — job `vm-install` в `distro.yml`: ночью, на main и вручную |
| `tests/vm-disc.sh`, `tests/make-dvd.sh` | PLAY-020: DVD в виртуальном приводе сервера — медиасервер видит фильм, дорожки и главы без монтирования, отдаёт клип кусками, извлечение и повторная вставка, SELinux; диск делается на месте из пробной картинки |
| `tests/wifi-hwsim.sh`, `tests/wifi-hwsim-vm.sh` | DIST-032: Wi-Fi приложения (клиент NetworkManager, `tool/nm_probe.dart`) в VM Fedora Cloud с `mac80211_hwsim` — точки WPA2 и открытая, пользователь группы `kinolune` без root |
| `.work/` | локальные артефакты (диски, ключи SSH, логи); в git не попадает |

**Зеркало базового образа.** quay.io периодически удаляет старые digest-ы `fedora-bootc`, и сборка по закреплённому digest-у падает с «manifest unknown». Поэтому `Containerfile` и `installer/Containerfile` берут базу из зеркала `ghcr.io/denishumen/fedora-bootc` (публичный пакет). Workflow [`base-image-mirror.yml`](../.github/workflows/base-image-mirror.yml) копирует туда закреплённые digest-ы и текущий `:45` с теми же digest-ами (`skopeo copy --all --preserve-digests`) раз в неделю, при смене пина на main и вручную. Сменить базу: взять digest текущего `quay.io/fedora/fedora-bootc:45`, запустить `base-image-mirror` (или он уже скопировал его по расписанию), вписать digest в оба `Containerfile`. Переход на следующую Fedora — отдельная работа: [docs/dev/os-fedora-major.md](../docs/dev/os-fedora-major.md).

## Что в образе

- **`alpha-updated` — настоящий агент обновлений** (Go, DIST-009): бинарник `/usr/libexec/alpha/alpha-updated` собирается в стадии `go-build` `Containerfile`, API — только на unix-сокете `/run/alpha-updated/api.sock` (`root:alpha-admin 0660`, `alpha-updated.socket`), состояние — `/var/lib/alpha/updated`. Подробно — [updated/README.md](updated/README.md).
- **`alpha-media` — настоящий медиасервер Kinolune** (DIST-019): тот же сервер, что в `packaging/server`, собирается вместе с образом в стадии `media-build` (Rust из той же базы Fedora; исходники воркспейса `build-image.sh` кладёт в контекст `media-src`, параллельность — `MEDIA_JOBS`). Бинарник — `/usr/libexec/alpha/alpha-media`, HTTPS на :8487 с самоподписанным сертификатом, состояние — `/var/lib/alpha-media` (сертификат там же: его пиннит `alpha-updated` для вето перезагрузки). Медиатеки выбираются из шары `Media` (`ALPHA_MEDIA_ROOTS=/var/srv/media`), свои настройки — `/etc/alpha-media/env`. Юнит с `DynamicUser=yes`, `ProtectSystem=strict` и группами `render`, `video`, `alpha-users`, `alpha-admin`.
- **Один вход** (DIST-048): администратор системы — администратор медиасервера, люди из `alpha-users` — зрители. Код настройки не нужен, приложение входит именем и паролем системы. Свои аккаунты сервера без системы — пустые `ALPHA_MEDIA_SYSTEM_DOOR=` и `ALPHA_MEDIA_SYSTEM_PASSWORDS=` в `/etc/alpha-media/env`. Проверка — `tests/one-sign-in.sh <alpha-media>` (~2 мин, без образа ОС; там же перенос библиотеки между двумя btrfs-пулами).
- **Удаление фильмов из приложения** (SRV-030): удаляет не сервер, а хранитель — та же программа отдельным юнитом `alpha-media-keeper.service`, который запускается вместе с сервером. Он может менять только фильмы и то, что к ним относится, и только в шаре `Media`; сам сервер от права менять файлы отказывается. Корзина `.kinolune-trash` лежит на том же диске, что и фильм: у шары своя, у каждого пула своя. Он же пишет фильмы, присланные из приложения (SRV-037): файл растёт в `.kinolune-uploads` на том же диске, куда идёт, и встаёт на место целиком. Проверка — `tests/film-keeper.sh <alpha-media>` (~1 мин, без образа ОС).
- **FFmpeg медиасервера** — наша LGPL-сборка (`tools/ffmpeg/server.sh`, стадия `media-ffmpeg`) в `/usr/lib/alpha-media`, собрана против библиотек образа (`PA_FF_SYSTEM_LIBS=1`), поэтому в её libva загружаются драйверы VA-API образа. **OpenH264 в ОС нет**: бинарник Cisco можно брать только у Cisco, поэтому H.264 ОС кодирует аппаратно (`h264_vaapi`), а без GPU — только копирует поток. Драйверы: Intel — `libva-intel-media-driver`, `libvpl`, `intel-vpl-gpu-rt`; AMD — Mesa из Fedora (без H.264/HEVC; Mesa «freeworld» из RPM Fusion ждёт LEGAL-010). Что умеет машина — `vainfo`.
- **`alpha-admin`** (DIST-013) — настоящий бэкенд админки: HTTPS на :443 с самоподписанным сертификатом, :80 перенаправляет и отвечает `/health`; только LAN; работает от пользователя `alpha-admin`, права на D-Bus — через polkit-правило, пароли проверяет PAM-помощник `alpha-admin-auth`. Подробно — [admin/README.md](admin/README.md).
- **Samba** (DIST-018, ADR-0172): SMB3 только на 445 (NetBIOS выключен), `vfs_fruit` для macOS, `server string = Kinolune OS (%h)`. Статический `/etc/samba/smb.conf` подключает `/etc/samba/smb.conf.d/kinolune.conf`, который `alpha-samba-config.service` рендерит при каждой загрузке из настроек админки (`/var/lib/alpha/samba/settings.json`). Шары: `Media` → `/var/srv/media` (пользователи NAS читают и пишут), `Users` → `/var/srv/users/<имя>` (каждый видит только свою папку), `TimeMachine` → `/var/srv/timemachine/<имя>` (резервные копии Mac; предел размера считается от диска при каждой загрузке и не бывает меньше копий, которые уже есть, BUG-869). **Анонимного доступа по умолчанию нет**; чтение `Media` без пароля (для телевизоров) включается в админке, записи для гостя нет никогда. Пользователи NAS — люди в группах `alpha-users`, `wheel`, `alpha-admin`; пароль Samba = пароль пользователя (ставится при создании и смене пароля в админке, при входе в админку, из установщика). Типы SELinux шар — `samba_share_t` (`file_contexts.local`). **wsdd** (Windows), **Avahi** + nss-mdns (`<hostname>.local`, Samba сама анонсирует `_smb._tcp` и `_adisk._tcp`).
- **firewalld**: зона по умолчанию `home`; открыты http, https, 445/tcp, 8487/tcp, mdns, ws-discovery и стандартный dhcpv6-client. `ssh`, `samba-client` и NetBIOS 137–139 закрыты (DIST-018).
- **SSH выключен по умолчанию** и принимает только ключи (`/etc/ssh/sshd_config.d/40-kinolune.conf`). Только на свежей установке с ключами (метка установщика `/var/lib/alpha/ssh-keys-at-install` или `bootc install --root-ssh-authorized-keys` без установщика) `alpha-ssh-firstboot.service` один раз включает `sshd` и открывает порт; на обновлённой системе состояние SSH не меняется. Дальше — `PUT /api/v1/ssh` в админке.
- **NetworkManager** с Wi-Fi (`NetworkManager-wifi`, `wpa_supplicant`): группа `kinolune` (`sysusers.d`) по polkit-правилу `50-kinolune-network.rules` подключает сети, сканирует, включает и выключает Wi-Fi, сохраняет и забывает профили без root — для панели «Сеть» на главной Kinolune (DIST-032, ADR-0167).
- **smartd**, **chronyd**, **Cockpit** установлен, `cockpit.socket` выключен.
- **Обслуживание и уведомления** (DIST-016): smartd следит за всеми дисками, короткий самотест — по воскресеньям в 03:00, длинный — 1-го числа в 04:00 (`/etc/smartmontools/smartd.conf`); `raid-check.timer` проверяет массивы mdadm; `alpha-scrub.timer` раз в месяц делает `btrfs scrub` пулов; `alpha-space-check.timer` каждый час сравнивает заполнение `/var` и пулов с порогами 85 и 95 %. Всё, что требует внимания, становится уведомлением через `alpha-notify` (а `mdmonitor` с `PROGRAM /usr/libexec/alpha/alpha-notify-mdadm` в `mdadm.conf` — сразу при отказе диска); админка показывает их на главной. По желанию новое или более серьёзное уведомление уходит на почту и в ntfy (DIST-073), на языке установки. Telegram пока нет.
- **greenboot** (DIST-011): проверки после каждой загрузки нового деплоймента.
  - Обязательные, `usr/lib/greenboot/check/required.d/4*_kinolune_*.sh`: `/var` на запись, NetworkManager работает (не «в сети»: NAS без кабеля после обновления не откатывается), админка отвечает `/healthz`, медиасервер — `/health`, работает `smb.service`. Каждая ждёт свой сервис до 180 с (`ALPHA_HEALTH_WAIT` в `/etc/alpha/health.conf`).
  - Желательные, `wanted.d`: смонтирован раздел с данными из `install.json`, есть видеокарта. Их провал откат не вызывает.
  - Обязательная проверка не прошла: `red.d` сохраняет диагностику в `/var/lib/alpha/failed-updates/<время>/` (версия, `bootc status`, упавшие юниты, журналы медиасервера, админки, Samba, NetworkManager, grubenv; хранятся последние 10) и перезагружает. После `GREENBOOT_MAX_BOOT_ATTEMPTS=3` неудачных загрузок GRUB загружает прошлый деплоймент.
  - Стоковая проверка DNS репозиториев выключена (`/etc/greenboot/greenboot.conf`): NAS без интернета откатывал бы каждое обновление.
- `bootc-fetch-apply-updates.timer` и его `.service` **замаскированы**: обновлениями управляет `alpha-updated` (DIST-009) — скачивает в фоне, ставит в окне обслуживания и не перезагружает NAS во время просмотра.
- **`boot.automount` замаскирован** (BUG-310). На диске без отдельного раздела `/boot` (так ставит `bootc install to-disk`, установщик делает раздел) systemd вешает на `/boot` автомонтирование. При выключении оно может снять `/boot` раньше, чем `ostree-finalize-staged` допишет обновление, и тогда загружается прежняя версия.
- **Режим восстановления** (BUG-381, [ADR](../docs/adr/NNNN-os-recovery-login.md)). root закрыт, поэтому `rescue.service` и `emergency.service` запускают `alpha-rescue-login`: администратор вводит своё имя и пароль и получает командную строку root. Попасть туда самому: в меню загрузки `e`, в конец строки `linux` дописать `systemd.unit=rescue.target`, затем Ctrl+X. Вход в начальном образе загрузки (системный диск не найден) закрыт: остаётся флешка.
- **Свой модуль SELinux `kinolune-passwd`** (BUG-382), два правила: `/usr/share/alpha/selinux/kinolune-passwd.cil`. Служба `alpha-admin-priv@` работает с `NoNewPrivileges=yes`, и без правила `chpasswd` не переходил в свой домен `passwd_t`: пароль менялся, но программа оставалась в домене `unconfined_service_t` с полными правами, а в журнале был отказ. `NoNewPrivileges` остаётся: `passwd_t` может меньше, чем домен помощника, и правило никому не добавляет прав. Второе правило такое же, для шага дальше: `chpasswd` через PAM вызывает `unix_chkpwd` (домен `chkpwd_t`).
- **Свой модуль SELinux `kinolune-passwd`** (BUG-382), одно правило: `/usr/share/alpha/selinux/kinolune-passwd.cil`. Служба `alpha-admin-priv@` работает с `NoNewPrivileges=yes`, и без правила `chpasswd` не переходил в свой домен `passwd_t`: пароль менялся, но программа оставалась в домене `unconfined_service_t` с полными правами, а в журнале был отказ. `NoNewPrivileges` остаётся: `passwd_t` может меньше, чем домен помощника, и правило никому не добавляет прав.
- **Сбой ядра и зависание** (BUG-852): `usr/lib/bootc/kargs.d/22-kinolune-panic.toml` (`panic=30`, последние слова ядра остаются в памяти прошивки), аппаратный сторож на 2 минуты `usr/lib/systemd/system.conf.d/50-kinolune-watchdog.conf`. `kinolune-last-stop.service` при запуске говорит, если система в прошлый раз выключилась не сама: пропал свет, упало ядро или сработал сторож. Проверка — `tests/one-disk.sh`.
- **Экран восстановления** (DIST-039, `usr/libexec/alpha/kinolune-recovery`). Если система не смогла запуститься с диска, вместо оболочки dracut (в неё всё равно не войти: root закрыт) открывается экран с причиной и до трёх действий: перезагрузить, запустить прежнюю версию, выключить. Командной строки без пароля там нет: диск уже мог открыть чип TPM. Если не запускается сама версия системы, прежняя включится через 30 секунд без человека, но только один раз подряд; снова это разрешает удачный запуск (`greenboot/green.d/46_kinolune_recovery.sh`, он же оставляет в `grubenv` язык). Прежнюю версию выбирает GRUB: экран дописывает `/boot/grub2/custom.cfg`. Тот же экран стоит перед входом администратора в `emergency.service`. В initramfs его кладёт модуль dracut `95kinolune-recovery`. Тесты: `tests/recovery-screen.sh` (контейнер), `tests/vm-recovery.sh` (QEMU).
- **Свой модуль SELinux `kinolune-rescue`** (BUG-381), три правила, в обоих изданиях: наш вход в режим восстановления после проверки пароля передаёт дело штатному `sulogin`, и тот открывает командную строку администратора. SELinux остаётся включённым, пароль обязателен.
- **Версия и сборка** (BUG-428). Образ называет себя `0.1.0-alpha.1+45.20261230.1700` (`ALPHA_OS_VERSION` в `/usr/share/alpha/version` и метка `org.opencontainers.image.version`). До «+» — версия, одна для людей: установщик, веб-управление, терминал, приложение и страница загрузки. Она лежит в `distro/version.txt`, её меняет release PR компоненты `distro`. После «+» — сборка: релиз Fedora, день, номер запуска (у ISO с буквами: `iso131`). Сборка видна в подробностях и там, где иначе не отличить две сборки одной версии: экран обновлений, меню загрузки. В теге реестра «+» запрещён, поэтому тег — это только сборка. Строку собирает `scripts/os-version.sh`; агент обновлений сравнивает digest и дату образа, а не версию. Образы до BUG-428 знают только сборку, она и показывается.

## Брендинг Kinolune OS (DIST-003)

Имя ОС — **Kinolune OS** (DEC-004, ADR-0011). По правилам товарного знака Fedora изменённую сборку нельзя называть Fedora и показывать её логотипы, поэтому везде, где пользователь видит имя системы, — Kinolune OS, а Fedora упоминается только фактической ссылкой «based on Fedora Linux» (motd; в `/usr/lib/os-release` комментариев нет: image-builder их не принимает, ADR «live-ISO» п. 9). Всё делает `/usr/libexec/alpha/alpha-branding` при сборке образа:

| Где | Что |
|---|---|
| `/usr/lib/os-release` (`/etc/os-release`) | `NAME="Kinolune OS"`, `ID=kinolune-os`, `ID_LIKE=fedora`, `VERSION` = версия, `IMAGE_VERSION` = сборка, `PRETTY_NAME` = обе (для меню загрузки), `VARIANT_ID=nas`, `LOGO=kinolune-logo-icon`, `ANSI_COLOR` (lune.400), `DEFAULT_HOSTNAME=kinolune`, ссылки на наш GitHub |
| `/etc/system-release` | → `/usr/lib/kinolune-release` («Kinolune OS release …») |
| `/etc/issue`, `/etc/issue.net` | `\S{NAME} \S{VERSION}` (agetty берёт их из os-release) |
| `/usr/lib/motd.d/10-kinolune-os` | «Kinolune OS … — based on Fedora Linux 45» после входа по SSH |
| загрузчик | заголовки BLS ostree берутся из `PRETTY_NAME` («Kinolune OS … (ostree:0)»); в статическом `grub.cfg` bootupd бренда Fedora нет |
| иконки | `kinolune-logo-icon` в `hicolor` (копии логотипа v3 из `design/brand/export`, `branding/sync-assets.sh`) |
| `fastfetch` | `/etc/xdg/fastfetch/config.jsonc` для всех пользователей: логотип-знак Kinolune (`/usr/share/kinolune-os/fastfetch-logo.txt`, цвета бренда) и «OS: Kinolune OS …» |

Что остаётся «fedora» сознательно — это технические идентификаторы, по которым инструменты узнают семейство и релиз:

- `ID_LIKE=fedora` и `VERSION_ID=45` (номер релиза базы): их читают dnf, bootc, image-builder и скрипты; `rpm -E %fedora` и `releasever` dnf остаются 45 — тест это проверяет;
- `/etc/fedora-release` и `/etc/redhat-release` → `fedora-release`: файлы, по имени которых семейство определяют python `distro`, факты ansible и сторонние установщики;
- имена пакетов, репозитории `/etc/yum.repos.d`, ключи, каталог `EFI/fedora` (там подписанный shim).

Чего нет в базе и поэтому не нужно менять: `fedora-logos` (тест падает, если пакет появится, — тогда `dnf swap fedora-logos generic-logos`), тема Plymouth от Fedora (своя — ниже), `/etc/default/grub` и `grub2-mkconfig` (bootc использует статический конфиг bootupd + BLS), `lsb_release`.

Логотип для терминала: `python3 distro/branding/gen-fastfetch-logo.py` рисует знак (луна и «плей») полублоками по геометрии `design/brand/v3/mark-small.svg`; после правки бренда — `distro/branding/sync-assets.sh` (CI проверяет `--check`). Снимок — [docs/screenshots/progress/dist-003](../docs/screenshots/progress/dist-003/).

## Заставка: включение, выключение, обновление (DIST-043)

От прошивки до первого экрана системы видны только стеклянная луна и полоса; журнал — по Esc. Одинаково в Server и Desktop.

- **Тема** — `branding/plymouth/kinolune` (плагин Plymouth `script`). Движение задаёт `design/brand/v3/boot/motion.mjs`: круг 8 с без шва. В теме 54 картинки, между ними скрипт плавно переходит, поэтому хватает 4 МБ на два размера (1080p и 4K). Картинки читаются по одной, когда нужны. Пересобрать: `npm run boot:moon` в `design/`.
- **Полоса** показывает оценку Plymouth: какие службы уже готовы, по их времени в прошлую загрузку (`/var/lib/plymouth/boot-duration`). Назад не идёт. При самой первой загрузке прошлого раза нет, и полоса ползёт медленно, а в конце заполняется сразу.
- **initramfs** пересобирает `/usr/libexec/alpha/alpha-boot-splash` отдельным слоем до всего, что меняется с каждой версией. `UseSimpledrm=1`: картинка рисуется на экране, который включила прошивка, а драйверы видеокарт со своими прошивками (около 150 МБ) в initramfs не попадают и грузятся с диска.
- **Параметры ядра** — `usr/lib/bootc/kargs.d/20-kinolune-splash.toml`; доходят и до установленных систем с обновлением. Рядом `30-kinolune-build.toml` с номером сборки (пишет `alpha-branding`): ostree обновляет названия в меню загрузки, только когда меняется ядро или его параметры (BUG-428). **Меню GRUB** скрыто (`13_kinolune_quiet.cfg`), открывается по Esc, F4 или Shift в первую секунду. Эту часть bootupd пишет только при установке: на уже установленных системах меню мелькает, как раньше.
- **Переход в сеанс (Desktop).** Менеджер входа запускается, пока луна ещё движется. `kinolune-splash-end.service` ждёт сеанс и только тогда закрывает Plymouth, оставляя последнюю картинку; `kinolune-session` запускает композитор после этого. Приложение начинает с той же луны на том же месте (`KINOLUNE_OS_SESSION=tv`).
- **Время прошлой загрузки** Plymouth ищет до того, как подключён `/var`; `kinolune-boot-progress.service` просит его прочитать ещё раз.
- **Обновление** ставится при выключении (`ostree-finalize-staged`). `kinolune-update-screen.service` показывает полосу и «осталось ~N с»; время — по трём прошлым обновлениям этого компьютера, до первого — 10 с. До настоящего конца полоса ждёт на 95 %.
- **Пароль диска и сообщения** Plymouth показывает под луной, на месте полосы. Пароль спрашивается, когда TPM не открыл зашифрованный диск (DIST-022): подходит запасной ключ. Вопрос на языке системы, на неверный ключ экран отвечает (BUG-967): язык в initramfs читает `kinolune-disk-question` из `grubenv`.
- **Слабый или необычный экран.** Не успевает за движением — луна замирает. Нет графики — Plymouth сам переходит на текст. Последовательная консоль в `console=` — обычный журнал.
- **Лицензии:** `plymouth`, `plymouth-plugin-script`, `plymouth-plugin-label` — GPL-2.0-or-later, отдельные программы ОС, в клиенты не входят; их библиотеки — LGPL, MIT и подобные; шрифт Inter — OFL-1.1.

## Сборка

```bash
distro/scripts/build-image.sh localhost/alpha-os:dev            # или:
docker build -f distro/Containerfile -t localhost/alpha-os:dev distro
```

`bootc container lint` выполняется в конце сборки. Остаётся одно предупреждение из базового образа (`/var/lib/authselect/checksum`), на работу не влияет.

## Проверка на VM

Требования: docker (пользователь в группе `docker`) **или** rootful podman, `qemu-system-x86_64`, доступ к `/dev/kvm`, `ssh`, `python3`, ~6 GB на диске. Sudo на хосте не нужен.

```bash
distro/tests/vm-switch-rollback.sh          # ~10 минут; KEEP=1 — оставить VM и реестр
distro/tests/vm-install.sh                  # ~20 минут: установка по файлу ответов в QEMU (OVMF, NVMe)
```

Сценарий поднимает локальный реестр `registry:2` на `127.0.0.1:5000` (VM видит хост как `10.0.2.2`), собирает v1 и v2, ставит **стоковую** базу на raw-диск, загружает её в QEMU и по SSH проверяет:

1. `bootc switch 10.0.2.2:5000/alpha-os:dev` → загружен v1, сервисы живы, `/health` отвечает, `alpha-updated` отвечает на своём сокете (`660 root alpha-admin`), smbd слушает 445, зона firewalld `home`, таймер замаскирован; дальше агент на время сценария останавливается, чтобы не трогать bootc параллельно;
2. `bootc rollback` → снова стоковая база;
3. `bootc rollback` → снова v1;
4. в реестр под тем же тегом публикуется v2, `bootc upgrade --check` и `bootc upgrade` → загружен v2;
5. `bootc rollback` → v1;
6. `bootc switch` на v2 **по digest**, затем обратно на тег `:dev`; `bootc upgrade --check` снова отслеживает тег (нужно для поэтапной раскатки, DIST-012).

### Результат (2026-11-13)

Сценарий пройден целиком (`ALL STEPS PASSED`) на хосте Ubuntu с docker 29 и QEMU 10.2 (KVM, SeaBIOS, 2 vCPU, 3 GiB): базовый образ bootc 1.17.1, SELinux в VM — `Enforcing`. Все 6 шагов, включая переход на digest и возврат на тег. `smartd` в VM неактивен — у virtio-диска нет SMART, на железе это нормальная работа; в проверку сервисов он не входит.

### Почему именно так

- **Диск** пишется `bootc install to-disk --generic-image --via-loopback` из контейнера базового образа с `--privileged --pid=host -v /dev:/dev`. Нужны loop-устройства, `mkfs` и монтирование, поэтому **rootless podman не подходит**; docker из группы `docker` — подходит.
- **Источник** для установки — `docker://localhost:5000/…`, а не `docker-archive:`: `docker save` (containerd image store) отдаёт слои, которые ostree не принимает (`invalid gzip header`).
- **Реестр без TLS** разрешается файлом в `/etc/containers/registries.conf.d/` — и в контейнере-установщике, и в VM. Это только для тестов.
- **image-builder / bootc-image-builder** пока не используем: им нужен образ в containers-storage хоста (то есть podman), а на машине разработчика может быть только docker. Для ISO (DIST-007) — `image-builder … generic-iso` в CI на runner с podman.

## CI и подпись образов (DIST-002)

Workflow `.github/workflows/distro.yml`:

- **PR** (в том числе из форков) — только сборка, токен read-only, без секретов: `podman build` → `bootc-base-imagectl rechunk` (стабильные слои, обновление качает только изменённое) → `bootc container lint` → SBOM (syft, SPDX JSON, артефакт workflow) → `tests/signature-policy.sh`.
- **push в `main`** с изменениями в `distro/**` или в самом workflow (BUG-031: раньше этого триггера не было, и после первой ручной публикации новые версии не выходили) — то же, плюс push `ghcr.io/denishumen/alpha-os:<ver>` (`<ver>` = `45.YYYYMMDD.<run>`), подпись cosign по digest и SBOM как attestation (если есть секрет `COSIGN_PRIVATE_KEY`), но `:nightly` ещё не трогает. Рядом идут проверки в QEMU (`vm-install`, `vm-greenboot`, `vm-desktop`). Когда зелёные все, отдельная задача переносит `:nightly` на этот digest (CI-022). Красная, отменённая или пропущенная проверка оставляет `:nightly` на прежней сборке; версия `:<ver>` при этом уже опубликована. Проверки собирают свой образ из того же коммита, а не берут опубликованный. Ручной запуск на `main` (`promote: none`) делает то же. **Тег `os-vX.Y.Z`** (номер тот же, что в `version.txt`, иначе отказ) — публикует `:X.Y.Z` (без `:nightly`). Из PR ничего не публикуется.
- **promote** (ручной запуск, окружение `release`): переносит `:beta` или `:stable` на digest уже опубликованной версии. Если `distro/keys/alpha-os.pub` закоммичен, сначала проверяет подпись этим ключом; пока ключа нет — переносит неподписанную версию с предупреждением в журнале.

### Имя образа: пока `alpha-os`

Образ остаётся `ghcr.io/denishumen/alpha-os`: его уже отслеживают установленные системы (ISO до `0.0.0-ci.7` включительно), и одна и та же ссылка записана в установщике (`answers.DefaultImageRepo`, `build-iso.sh`), в Containerfile (`ALPHA_IMAGE_REPO`), в CI (`IMAGE_REPO`) и в политике подписи. Переименование в `kinolune-os` — отдельно, в BUG-034: сначала публиковать оба имени, затем обновление ОС само делает `bootc switch` на новое имя.

### Транспорт обновлений на устройстве

bootc хранит в origin развёртывания, как проверять обновления: `ostree-image-signed:` (по `containers-policy.json`) или `ostree-unverified-registry:`. Со **стоковой** политикой (`default: insecureAcceptAnything`) bootc отказывается работать с подписанным транспортом: `containers-policy.json specifies a default of insecureAcceptAnything; refusing usage` — `bootc upgrade` и `alpha-updated` получают эту ошибку всегда (проверено в QEMU, BUG-031).

- Установщик (если в файле ответов не задано `image.enforce_signature_policy`) читает `/usr/share/alpha/version` образа-полезной нагрузки: `ALPHA_SIGNATURE_POLICY=enforce` → `--enforce-container-sigpolicy`, `off` → обычный транспорт реестра. Пока ключа нет, устройства ставятся с `ostree-unverified-registry:` и обновляются.
- `alpha-updated` при смене канала (`bootc switch`) добавляет `--enforce-container-sigpolicy`, только если загруженный образ собран с политикой (`enforce`), — иначе смена канала выключила бы проверку подписи на подписанном устройстве.
- **Переход на подписи позже.** Когда владелец закоммитит ключ, образы станут `enforce`, но origin уже установленных устройств останется неподписанным. После обновления до такого образа на устройстве один раз: `sudo bootc switch --enforce-container-sigpolicy ghcr.io/denishumen/alpha-os:stable` (или `:beta`) и перезагрузка; дальше `bootc` и `alpha-updated` проверяют подпись. Автоматизировать этот шаг в `alpha-updated` — вместе с DIST-012.

Подпись — cosign v2 **с ключом** (не keyless, 05 §4.2 п.4): подпись лежит рядом с образом как `<repo>:sha256-<digest>.sig`, этот формат проверяет containers/image, а значит и bootc.

### Политика на устройстве

`/usr/libexec/alpha/alpha-signature-policy` ставит при сборке:

- `/etc/containers/policy.json`: `default: reject`; для `ghcr.io/denishumen/alpha-os` — `sigstoreSigned` с ключом `/usr/share/alpha/keys/alpha-os.pub` и `matchRepository` (подходит и для тегов-каналов, и для digest); локальное `containers-storage` разрешено;
- `/etc/containers/registries.d/alpha-os.yaml`: `use-sigstore-attachments: true`.

Режим задаёт build-arg `ALPHA_SIGNATURE_POLICY`: `auto` (по умолчанию: включить, если в `distro/keys/` есть `alpha-os.pub`), `enforce` (без ключа сборка падает), `off` (стоковая политика; так собирает образы VM-тест с локальным реестром). Режим записан в `/usr/share/alpha/version`.

Пока ключ не закоммичен, CI публикует образ **без** политики и без подписи (с предупреждением) — так нельзя «закирпичить» устройства политикой раньше, чем появятся подписи. Если ключ закоммичен, а секрета нет, публикация падает.

### Тест «неподписанный образ отклоняется»

`distro/tests/signature-policy.sh IMAGE` (в CI на каждом PR; локально нужен `cosign` v2): генерирует одноразовую пару ключей, кладёт в локальный реестр крошечные образы и **внутри собранного образа ОС** (его skopeo и containers/image — тот же стек, которым тянет обновления bootc) ставит политику с тестовым ключом. Ожидается: подписанный — принят; неподписанный, подписанный чужим ключом и образ из другого репозитория — отклонены. Если образ собран с `enforce`, дополнительно проверяется сама поставляемая политика.

### Шаги владельца (один раз)

Агенты ключи не создают и секреты не заводят.

1. Локально, на доверенной машине: `cosign generate-key-pair` (cosign v2), надёжный пароль. Появятся `cosign.key` и `cosign.pub`. `cosign.key` в репозиторий **не** класть; хранить офлайн-копию.
2. Settings → Secrets and variables → Actions: секрет `COSIGN_PRIVATE_KEY` = содержимое `cosign.key`, `COSIGN_PASSWORD` = пароль.
3. Settings → Environments: создать `release` с обязательным ревьюером (владелец) — для promote.
4. PR: `cosign.pub` → `distro/keys/alpha-os.pub`. С этого коммита образы собираются с `enforce`, а CI сверяет подпись этим ключом.
5. После первой публикации: пакет `alpha-os` в GHCR сделать **public** (иначе устройства не скачают образ) и связать с репозиторием.
6. Позже — перенос ключа в KMS (`cosign --key gcpkms://…`/`awskms://…`) и ротация: новый образ сначала поставляет оба ключа.

Шаги 1–4 можно сделать и после первой публикации: пока ключа нет, образы публикуются без подписи (см. «Транспорт обновлений на устройстве»).

### Шаги владельца: публикация и каналы

1. **Новая версия.** Достаточно влить PR с изменениями в `distro/**`: workflow `distro` на `main` публикует `:<ver>` и, когда прошли проверки в QEMU, переносит `:nightly` (около полутора часов). Если проверка упала случайно: «Re-run failed jobs» в том же запуске, после зелёной `:nightly` переедет сам. Назад, на сборку старше нынешней, он не переносится (`distro/scripts/move-nightly.sh`). Вручную: Actions → distro → Run workflow, ветка `main`, `promote: none`. Номер версии — в сводке запуска («Pushed …:<ver>»).
2. **Проверка.** `skopeo inspect docker://ghcr.io/denishumen/alpha-os:<ver>` без входа (анонимно) показывает образ; с ключом — `cosign verify --key distro/keys/alpha-os.pub ghcr.io/denishumen/alpha-os:<ver>`.
3. **Promote.** Actions → distro → Run workflow, ветка `main`, `promote: beta` (или `stable`), `version: <ver>`. Запуск ждёт одобрения в окружении `release`. Обычно: сначала `beta`, через несколько дней та же версия — в `stable`.
4. **Откат канала.** Тот же promote с предыдущей версией: тег переносится назад, устройства, которые ещё не обновились, остаются на ней.

### Как обновляется установленная система

- **Админка**: `https://<имя>.local` → «Обновления» → «Проверить» → «Установить сейчас» (через `alpha-updated`; перед перезагрузкой — снапшот `/var`). Автоматически — в окне обслуживания, если включено.
- **Консоль** (SSH или локально): `sudo bootc upgrade --check` → `sudo bootc upgrade` → `sudo systemctl reboot`. Откат на предыдущую версию: `sudo bootc rollback` и перезагрузка. Текущее состояние: `sudo bootc status`.
- **Системы с ISO `0.0.0-ci.7` и раньше** отслеживают `ostree-image-signed:docker://ghcr.io/denishumen/alpha-os:stable` и со стоковой политикой не могут даже проверить обновления. Один раз, когда в реестре появится `:stable`: `sudo bootc switch ghcr.io/denishumen/alpha-os:stable` (без флагов — это переключает на обычный транспорт и сразу скачивает текущую `:stable`), затем `sudo systemctl reboot`. Дальше — как выше.

## Исправления безопасности (BUG-390)

Новый ISO для них не нужен: установленная система берёт обновления из реестра.

1. База `fedora-bootc` закреплена по digest в обоих Containerfile. По понедельникам workflow `distro-base` открывает PR, который передвигает её на текущую (`distro/scripts/update-base.sh`), и запускает на его ветке проверки в QEMU.
2. PR вливают, когда проверки зелёные. После слияния сборка попадает в `:nightly`, когда пройдут проверки на `main`.
3. В `:beta` и `:stable` сборку переносит владелец (promote). Пока он этого не сделал, у людей исправления нет.
4. Каждый день `distro/scripts/security-age.py` сверяет `:nightly` со списком исправлений Fedora. Если серьёзному (Critical, Important) больше 14 дней, проверка красная. За возрастом `:stable` она не следит.

PR, который открыл сам GitHub Actions, не запускает обычные проверки PR. Чтобы они пошли, закройте его и откройте снова.

## Исходный код программ (BUG-388)

В каждом образе есть `/usr/share/kinolune-os/sources`: список всех пакетов и текст, где взять исходники. Для ISO их собирает `distro/scripts/collect-sources.py`. Подробно и что должен прочитать юрист — [docs/legal/os-sources.md](../docs/legal/os-sources.md).

## Ограничения прототипа

- Вето перезагрузки — адрес медиасервера `/api/v1/system/activity` (SRV-019) по HTTPS с пиннингом сертификата.
- Аппаратный транскод на AMD без H.264/HEVC, пока нет Mesa «freeworld» (LEGAL-010); NVIDIA — отдельный вариант образа (05 §4.3).
- Пакеты не залочены по версиям (lockfile — отдельной задачей).
- Офлайн-обновления с USB (`oci-archive`) политикой пока отклоняются: проверку подписи для них решим вместе с офлайн-обновлением.
- Проверено только в QEMU/KVM; железо (Intel N100, AMD APU, `vainfo`, QSV/VAAPI) — отдельно.
