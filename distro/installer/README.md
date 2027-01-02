<!-- SPDX-License-Identifier: MPL-2.0 -->
# distro/installer — `alpha-installer` (Go)

Установщик NAS-ОС ([исследование 05 §2.3–2.4](../../docs/research/05-nas-linux-distro.md), [ADR-0010](../../docs/adr/0010-nas-os-phase0.md)). В нём **обнаружение дисков** (DIST-004), **установка по файлу ответов** (DIST-005, решения — [ADR-0166](../../docs/adr/0166-installer-disk-layout.md)), **полноэкранный установщик** (TUI, DIST-006, [ADR-0170](../../docs/adr/0170-installer-tui.md)), **установщик в браузере** (DIST-021) и **live-ISO** (DIST-007, ниже).

## Обнаружение дисков (`internal/disks`)

Пакет работает **только на чтение**. Он запускает `lsblk -J -b -o …`, `udevadm info --query=property` и, если попросить, `smartctl -H -j`, а также читает `/sys/block/*/device/model` и `/proc/cmdline`. На блочные устройства он ничего не пишет.

Что пакет делает:

- **Человеческое имя.** Для NVMe модель берётся из sysfs, для остальных — `MODEL` из lsblk, затем `ID_MODEL_ENC` из udev. Пробелы нормализуются, бренд приводится к написанию «как на коробке»: `Samsung SSD 990 PRO 1TB` → `Samsung 990 PRO 1TB`, `WDC WD40EFRX-68N32N0` → `WD WD40EFRX-68N32N0`, `ST4000VN008` → `Seagate ST4000VN008`, `WD_BLACK SN850X` → `WD Black SN850X`. У USB, SAS и SCSI к модели добавляется `VENDOR`, если он не общий (`ATA`, `Generic`). Если модели нет совсем, имя строится как «вендор + тип + размер», например `JMicron USB drive 500 GB` или `Virtual disk 69 GB`.
- **Размер в десятичных единицах**, как на коробке: 1 TB = 10¹² байт (`1000204886016` → `1.0 TB`).
- **Шина и тип носителя**: NVMe, SATA SSD/HDD, SAS HDD, USB, eMMC, SD/MMC, virtio. Для QEMU и VirtualBox пишется «virtual».
- **Исключённые устройства** возвращаются с причиной, чтобы интерфейс мог объяснить, почему диска нет в списке:
  - `virtual-device` — loop, zram, ram, nbd;
  - `optical` — `sr*`;
  - `boot-media` — собственная загрузочная флешка установщика или диск, с которого работает текущая система. Признаки: в поддереве смонтирован `/run/initramfs/live`, `/`, `/sysroot` или `/boot`, либо совпадает метка, UUID или путь из `root=live:…` в `/proc/cmdline`; это работает и при `rd.live.ram=1`;
  - `no-media` — пустой картридер;
  - `read-only`;
  - `too-small` — меньше ≈20.4 GB (ESP 1 GiB + `/boot` 2 GiB + корень 16 GiB + GPT, DIST-005);
  - `hardware-area` — `mmcblkXbootN` и `rpmb`.
- **Признаки существующих данных**: таблица разделов (GPT или DOS) и число разделов; файловые системы с метками; участники mdraid вместе с массивом и ФС на нём; LVM, LUKS, ZFS (с именем пула), swap; ESP («вероятно, установлена ОС»); Microsoft reserved («Windows»); смонтированные разделы; провал SMART.

Результат возвращается как `[]disks.Disk`. JSON-форма этой структуры — контракт для TUI и веб-установщика. Тексты находок в `Finding.String()` даны на английском и служат запасным вариантом; локализует их TUI по полю `Kind`.

## Установка (`internal/install`, `internal/answers`)

```bash
alpha-installer install --answers answers.json --dry-run   # проверить файл и напечатать план, диски не трогаются
alpha-installer install --answers answers.json             # в терминале спросит имя диска для подтверждения
alpha-installer install --answers answers.json --yes       # без вопросов (автоматическая установка, CI)
alpha-installer install --answers answers.json --dry-run --from DIR   # план на записанном снимке дисков
```

Запускается от root на live-системе. Что происходит:

1. **Выбор диска.** Путь из файла ответов (`/dev/disk/by-id/…` надёжнее, чем `/dev/sdX`) разрешается и сверяется с пробой дисков. Установка **отказывается**, если это загрузочный носитель установщика или диск текущей системы, loop/zram, оптический или read-only привод, раздел вместо диска, диск меньше ≈20.4 GB или на нём что-то смонтировано. Остальные диски не трогаются: команды записи получают только выбранный диск и его разделы.
2. **Разметка** (GPT, только UEFI) через `wipefs` + `sfdisk`:

   | # | Метка | Размер | ФС | Точка монтирования |
   |---|---|---|---|---|
   | 1 | `EFI-SYSTEM` | 1 GiB | vfat | `/boot/efi` |
   | 2 | `boot` | 2 GiB | ext4 | `/boot` |
   | 3 | `root` | остаток или `root_size_gib` | btrfs | `/`, `/var` = сабволюм `@var` |
   | 4 | `kinolune-data` (если `data_partition`) | остаток | btrfs | `/var/srv/pools/<data_pool>` |

3. **`bootc install to-filesystem`** из `containers-storage` (офлайн-образ ISO) с `--target-imgref` на реестр, `--enforce-container-sigpolicy` и `--skip-finalize`. По умолчанию bootc запускается в привилегированном контейнере самого образа (`podman run --pull=never …`), `runner: "host"` вызывает `bootc` живой системы с `--source-imgref`.
   С `disk.encrypt` (DIST-022, [ADR](../../docs/adr/NNNN-system-disk-encryption.md)) разделы 3 и 4 — тома LUKS2 `kinolune-root` и `kinolune-data`, файловые системы на них. Ключи: TPM (PCR 7), запасной ключ (показывается один раз: на экране, на странице или в конце `install --answers`) и файл в `/etc/cryptsetup-keys.d` на самом корне. Аргументы ядра — `rd.luks.name` и `rd.luks.options=…=tpm2-device=auto,tries=0`, раздел данных — в `/etc/crypttab`. В установленной системе ключами занимается `/usr/libexec/alpha/kinolune-disk-key`.
4. **Настройка:** сабволюм `@var` с содержимым `/var` и строка в `/etc/fstab`; `/etc/hostname`; пользователь в группе `wheel` с паролем yescrypt и домашним каталогом `/var/home/<имя>`; NetworkManager-подключение `kinolune-lan`; `/var/lib/alpha/install.json`; метки SELinux (`setfiles`).

### Издание: Server и Desktop (DIST-042)

На носителе одно издание. Его записывает `build-iso.sh` (`ALPHA_EDITION` в `/usr/share/alpha/installer/version`), установщик читает его и спрашивает только то, что нужно этому изданию. Файл ответов другого издания не принимается. Если образ на носителе от другого издания, установщик отказывает до записи на диск (при `image.runner: host` образ не читается, этой проверки нет). Посмотреть план для другого издания: `--dry-run --edition desktop`.

Чем отличается Desktop:

- **Диск.** Весь диск достаётся одной системе, `data_partition` нельзя. Личные папки и так лежат на том же btrfs, что и система; раздел для хранилища отнял бы у них место, а хранилищами управляет только Server. Проверка дисков та же, что у Server.
- **Шифрование.** Такое же: LUKS2 и чип TPM 2.0. Без чипа экрана о диске нет, причина написана на последнем экране.
- **Пользователь.** Входит в `wheel` и `kinolune`. Первого из группы `kinolune` система впускает сама, поэтому `viewer` не создаётся. Пароль для общих папок установщик не готовит: сервер в Desktop выключен, его включает «Настройка сервера».
- **Запуск.** Кинорежим или рабочий стол: `~/.local/state/kinolune-session/boot`.
- **Клавиатура.** Раскладки Plasma (`~/.config/kxkbrc`), переключение Alt+Shift. Первой всегда идёт английская: в ней вводили пароль в установщике.
- **Язык и время.** `/etc/locale.conf` и `/etc/localtime`. Язык — тот, что выбран в установщике. Часовой пояс страница берёт у телефона (старые имена вроде `Europe/Kiev` заменяются нынешними), экран предлагает по языку.
- **Сеть.** Для установки она не нужна. Установщик знает только проводные порты; к Wi-Fi подключаются на рабочем столе.
- **Обновления.** `ghcr.io/denishumen/alpha-os-desktop:<channel>`. Этот канал ещё не публикуется.

### Файл ответов (схема версии 1)

JSON, неизвестные поля — ошибка, все ошибки показываются сразу. Пример — [examples/answers.json](examples/answers.json).

| Поле | Обязательно | По умолчанию | Что это |
|---|---|---|---|
| `version` | да | — | всегда `1` |
| `edition` | | издание носителя | `server` или `desktop` |
| `start` | | `tv` | только Desktop: что открыть при запуске, `tv` или `desktop` |
| `keyboard` | | по языку, например `us,ua` | только Desktop: до четырёх раскладок XKB, активна первая |
| `timezone` | | по языку: `Europe/Kyiv` или `UTC` | только Desktop: часовой пояс |
| `disk.path` | да | — | весь диск: `/dev/disk/by-id/…` или `/dev/nvme0n1` |
| `disk.data_partition` | | `false` | остаток диска становится хранилищем (DIST-077): общие папки, приложения, версии и личные папки на том же диске |
| `disk.root_size_gib` | | `64` (только с `data_partition`) | размер корня, не меньше 16 |
| `disk.encrypt` | | `false` | зашифровать корень и раздел данных (LUKS2), нужен TPM 2.0 |
| `disk.data_pool` | | `media` (только с `data_partition`) | имя хранилища: строчные латинские буквы и цифры, до 16 |
| `hostname` | | `kinolune`, Desktop: `kinolune-tv` | имя хоста (a-z, 0-9, `-`) |
| `user.name` | да | — | администратор (a-z, 0-9, `-`, `_`; не `root`) |
| `user.full_name` | | — | полное имя |
| `user.password_hash` | одно из двух | — | yescrypt-хеш `$y$…` (`mkpasswd -m yescrypt`), рекомендуется для файлов на диске |
| `user.password` | одно из двух | — | открытый пароль; хешируется yescrypt при установке |
| `user.ssh_authorized_keys` | | — | открытые ключи SSH пользователя |
| `network.mode` | | `dhcp` | `dhcp` или `static` |
| `network.interface` | | любой проводной | например `enp1s0` |
| `network.address`, `gateway`, `dns` | для `static` | — | `192.168.1.20/24`, `192.168.1.1`, `["192.168.1.1"]` |
| `image.channel` | | `stable` | `stable` или `beta` |
| `image.target` | | `ghcr.io/denishumen/alpha-os:<channel>`, Desktop: `alpha-os-desktop` | что отслеживает `bootc upgrade`; только реестр, не локальный путь |
| `image.source` | | `containers-storage:<target>` | офлайн-образ в хранилище live-системы |
| `image.enforce_signature_policy` | | по образу | не задано: `true`, если образ собран с ключом проекта (`ALPHA_SIGNATURE_POLICY=enforce` в `/usr/share/alpha/version`), иначе `false` — со стоковой политикой bootc отказывается работать с подписанным транспортом и система не обновится (BUG-031); `false` — неподписанные тестовые образы |
| `image.runner` | | `podman` | `podman` или `host` |
| `root_ssh_authorized_keys` | | — | ключи для root (CI, опытные пользователи) |
| `kernel_args` | | — | дополнительные аргументы ядра |
| `language` | | `ru` | язык первого запуска (`ru`, `uk`, `en`…), пишется в `install.json` |

## Полноэкранный установщик (`alpha-installer tui`, DIST-006)

```bash
alpha-installer tui                                  # на live-системе (от root): мастер установки
alpha-installer tui --dry-run                        # все экраны и план, диски не трогаются
alpha-installer tui --from DIR                       # то же на записанном снимке дисков (без root)
alpha-installer tui --answers kinolune-answers.json  # повторная установка: экраны заполнены из файла
```

Мастер на Bubble Tea (`internal/tui`) задаёт вопросы файла ответов по одному экрану и передаёт ту же структуру `answers.Answers` тому же установщику: проверки — `answers.Validate`, выбор диска — `install.ResolveTarget`, установка — `install.Installer`. Своей логики разметки у него нет.

| # | Экран | Что там |
|---|---|---|
| 1 | Язык | Українська (по умолчанию), English, Русский |
| 2 | Диск | модель, размер, шина, хвост S/N; «будет стёрто» с находками; какие диски не предлагаются и почему (загрузочная флешка, смонтирован, мал, оптический, виртуальные); `R` — обновить |
| 3 | Разметка | весь диск системе или «остаток под данные»: размер системы (ГиБ) и имя пула |
| 4 | Имя хоста | `kinolune` по умолчанию; адрес в сети `https://<имя>.local` |
| 5 | Администратор | имя (`admin`), полное имя, пароль скрытым вводом дважды (не короче 8) |
| 6 | Сеть | DHCP по умолчанию или статика (адрес/префикс, шлюз, DNS); порт — любой проводной или конкретный из `/sys/class/net` |
| 7 | Сводка | все ответы, предупреждение о стирании, подтверждение вводом имени диска (`nvme0n1` или `/dev/nvme0n1`) |
| — | Прогресс | как в pacman (DIST-034): строка с полосой на каждую задачу — разметка, файловые системы, копирование образа (МБ из МБ, скорость, оставшееся время), загрузчик, пользователь и сеть, завершение; сверху общая полоса с общим ETA; `L` — журнал команд (полный — в `/run/alpha-installer/install.log`) |
| — | Итог | успех: что дальше (вынуть флешку, перезагрузить, открыть `https://<имя>.local`), перезагрузка, выключение, сохранение файла ответов; ошибка: текст, хвост журнала, «назад к подтверждению» |

Клавиши: стрелки и Tab — поля, Пробел/←/→ — переключатели, Enter — дальше, Esc — назад, Ctrl+C — выход (текстовое меню, перезагрузка, выключение; во время установки недоступен). Экран рассчитан на консоль Linux и последовательную консоль: 80×24 (размер 0×0 считается 80×24), только простые символы и 16 цветов, выделение дублируется маркером `> `.

**Файл ответов для повторных установок.** После установки экран «Сохранить файл ответов» пишет `kinolune-answers.json` на флешку (FAT, exFAT, ext4, btrfs, XFS, NTFS; кроме загрузочной флешки и целевого диска) или в `/root` live-системы. Пароль сохраняется только yescrypt-хешем из `/etc/shadow` установленной системы; после `--dry-run` хеша нет, и экран предупреждает, что пароль будет открытым текстом. Такой файл находит пункт 2 текстового меню, а `--answers` подставляет его в экраны (пустой пароль — оставить хеш из файла).

**Прогресс.** Установщик сообщает о каждой задаче событиями (`internal/install/progress.go`): начало, «сделано N из M», конец, ошибка. Копирование образа меряется по байтам, записанным на целевой диск (`/sys/block/<диск>/stat`), против ожидаемого объёма — распакованный размер payload (`podman image inspect`) × `CopyRatio` (btrfs zstd и дедупликация ostree); полоса не доходит до 100 %, пока bootc не перешёл к загрузчику. У загрузчика объёма нет — бегущий блок и время. Общая полоса и ETA: оставшееся время текущей задачи по скорости, остальных — по типичной длительности `Expected` (замер установки ISO в QEMU), полоса = прошло / (прошло + осталось). Поток событий пишется в `/run/alpha-installer/progress.jsonl`; `alpha-installer progress [FILE]` печатает время каждой задачи и прогноз общего времени на 25/50/75 % и падает, если задача не закончилась, копирование не двигалось или прогноз на середине ошибся больше чем на 25 %. Записанный поток из QEMU — эталон тестов экрана (`internal/tui/testdata/progress/`).

Флаги: `--lang uk|en|ru`, `--lang-file FILE` (язык читается и записывается обратно), `--action-file FILE` (итоговое действие: `reboot`, `poweroff`, `menu`), `--log FILE`, `--lock FILE` (общий с текстовым меню `flock`), `--save-local FILE`, `--no-smart`.

### Установщик в браузере (`alpha-installer web`, DIST-021)

```bash
alpha-installer web                                     # на live-системе (от root): :443 и переадресация с :80
alpha-installer web --from DIR --listen 127.0.0.1:8443 --redirect "" --pin 123456 \
    --state /tmp/web.json --log ""                      # на записанном снимке дисков, без root: только план
```

Страница (`internal/web`, без зависимостей и сборки) задаёт те же вопросы, что и экраны, и отдаёт ту же `answers.Answers` тому же установщику: проверки общие (`internal/tui/shared.go`), окружение — `tui.Env`. Решения — [ADR «Установщик в браузере»](../../docs/adr/NNNN-installer-in-a-browser.md).

- **PIN.** 6 случайных цифр при запуске; `web` пишет их в `/run/alpha-installer/web.json` (0600), первый экран читает файл каждые 3 секунды и показывает адрес и PIN. Первую минуту `web` ищет `kinolune-pin.txt` на USB-флешках с FAT или exFAT (монтирует только для чтения). После 5 неверных PIN — минута паузы для всех.
- **API** (`/api/…`). Без сессии отвечает только `hello` (версия, языки, тексты) и `login`; остальное — 401. `machine` — диски и порты, `check` — ошибки по шагам, `install` — запуск (нужно имя диска), `status` — прогресс и журнал, `answers` — файл ответов с хешем, `power` — перезагрузка или выключение.
- **Диск** страница называет отпечатком (модель, серийный номер, WWN, размер): подмена диска между показом и установкой даёт отказ.
- **Стили** — только токены: `internal/web/static/tokens.css` пишет `design/scripts/tokens-build.mjs`.
- **Служба** live-системы — `alpha-live-web.service`, имя в сети — `kinolune-setup.local` (`live/etc/hostname`, avahi).

## `/var/lib/alpha/install.json`

Читают админка и `alpha-updated` при первом запуске; секретов нет. Поля: `schema` (1), `install_id`, `installed_at`, `installer_version`, `hostname`, `language`, `admin_user`, `update_channel`, `image` (`source`, `target`, `signature_policy_enforced`), `disk` (`model`, `size`, `path`), `filesystems` (метка → UUID), `data_pool` (`name`, `mountpoint`, `uuid` или `null`), `network`, `first_boot`.

## Live-ISO (DIST-007)

ISO установщика собирает `distro/scripts/build-iso.sh` (решения — [ADR-0169](../../docs/adr/0169-live-iso.md)):

```bash
distro/scripts/build-iso.sh                       # → distro/.work/iso/kinolune-os-<версия>-x86_64.iso (+ .sha256, iso-info.txt)
distro/tests/iso-boot.sh distro/.work/iso/kinolune-os-*.iso   # загрузка в QEMU/OVMF до меню установщика
```

1. Собирается образ ОС (`distro/Containerfile`) — он же **payload**: `image-builder` кладёт его в `containers-storage` ISO под именем `ghcr.io/denishumen/alpha-os:stable` (`PAYLOAD_TARGET`). Файл ответов по умолчанию ставит именно его (`image.source = containers-storage:<image.target>`), без сети, а установленная система потом обновляется из реестра.
2. Собирается live-образ `installer/Containerfile` — от **той же** закреплённой базы fedora-bootc: одинаковые файлы squashfs хранит один раз, поэтому базовые слои payload почти не увеличивают ISO. В live-образе: `alpha-installer`, инструменты разметки, podman, `smartctl`, `nano`; нет документации, man-страниц, чужих локалей и прошивок GPU/NPU/аудио/WWAN; initramfs с `dmsquash-live`, сжатие zstd.
3. `image-builder build generic-iso --bootc-ref <live-образ> --bootc-installer-payload-ref <payload>` по [`live/usr/lib/image-builder/bootc/iso.yaml`](live/usr/lib/image-builder/bootc/iso.yaml): метка тома `Kinolune-OS-Installer`, меню GRUB «Install Kinolune OS», «… (basic graphics)» (`nomodeset`), «… (copy to RAM …)» (`rd.live.ram=1`).
4. Размер проверяется: ISO должен быть меньше 1.9 GiB (`MAX_ISO_BYTES`), иначе скрипт падает.

**Desktop:** `distro/scripts/build-iso.sh --desktop` кладёт на носитель издание Desktop, файл называется `kinolune-os-desktop-<версия>-x86_64.iso`. Приложение берётся из DNF-репозитория проекта, из своего пакета — с `APP_RPM=файл.rpm`. ISO занимает 2,7 GiB (2027-01-02) и не помещается в один файл GitHub Releases. Предел для него 3,9 GiB (файл на FAT32), точный размер скрипт пишет в `iso-info.txt`. Для сборки нужно около 40 ГБ свободного места; до конца она пройдена только с готовым образом (`PAYLOAD_IMAGE`). На флешку он пишется как обычно; для скачивания есть свой адрес ([публикация образов](../../docs/dev/os-iso-publishing.md)).

Всё выполняется в привилегированном контейнере-помощнике Fedora 45 (podman + image-builder): хосту нужен только docker или rootful podman. Переменные — в шапке скрипта.

**Что видит пользователь.** После загрузки на tty1 (и на последовательной консоли `ttyS0`, если она указана ядру) вместо приглашения входа запускается `alpha-live-installer`. Он открывает полноэкранный установщик (`alpha-installer tui`, см. выше). Если TUI не запустился или пользователь вышел из него в меню (Ctrl+C), работает текстовое меню на языке, выбранном в TUI (или с выбором языка English, Українська, Русский):

1. показать диски (`alpha-installer disks --all`);
2. найти файл ответов на флешке — `kinolune-answers.json` или `answers.json` в корне любого раздела, кроме самого ISO; файл копируется в `/root/answers.json`;
3. написать файл ответов из примера в редакторе `nano`;
4. проверить файл: план установки, ничего не записывается (`--dry-run`);
5. установить: `alpha-installer` покажет план и попросит ввести имя диска; после успеха — перезагрузка;
6. командная строка (`exit` — назад в меню); 7 — перезагрузка; 8 — выключение; 9 — снова полноэкранный установщик (с файлом ответов из пунктов 2–3, если он есть).

Пункт 0 задаёт новый пароль администратору уже установленной системы (`alpha-new-password`, BUG-868). Зашифрованный диск он открывает только запасным ключом, не чипом TPM (BUG-966).

`ALPHA_TEXT_MENU=1` в окружении юнита отключает TUI. На других консолях (Alt+F2…) — обычный вход root без пароля, `sshd` в live-системе выключен.

**Особенности live-системы** (подробно — в ADR): payload читается прямо из squashfs (`/run/rootfsbase/var/lib/containers/storage` как хранилище образов только для чтения, `storage.rootful.conf.d/10-alpha-live.conf`), потому что слои podman не работают поверх overlayfs live-корня; SELinux в live-системе выключен (`selinux=0`), чтобы метки целевой системы ставились по её собственной политике; `kmsconvt@tty1` замаскирован — tty1 принадлежит установщику; `/var/tmp` лежит в памяти, поэтому большие слои образа `bootc` распаковывает на диск, на который идёт установка (BUG-931).

Компьютер без UEFI (BUG-426): `FIRMWARE=bios distro/tests/iso-boot.sh <iso>` загружает ISO с SeaBIOS. Первый экран говорит, что включить, дальше него не пройти, `install --yes` отказывает, диск после проверки тот же.

Полная офлайн-установка с ISO в QEMU: `INSTALL=1 distro/tests/iso-boot.sh <iso>` — после проверок меню ставит ОС на виртуальный NVMe (неподписанный тестовый payload) и загружает установленный диск до приглашения входа. `INSTALL=web` ставит то же самое со страницы установщика (DIST-021): PIN с экрана, отказы без PIN, установка по HTTPS, «Перезагрузить».

Desktop в QEMU: `EDITION=desktop INSTALL=web SHOT=/путь/screen.ppm distro/tests/iso-boot.sh <iso>` (или `INSTALL=1`, с шифрованием — `ENCRYPT=1`). После установки тест входит по последовательной консоли и проверяет группы, раскладки, язык, пояс, источник обновлений и то, что на экране рабочий стол созданного человека, а не `viewer`.

Ещё для проверки установки: `OTHER_DISK=1` ставит рядом диск с файлами и сверяет его байт в байт, `EMPTY=1` даёт чистый диск, `START=tv` выбирает кинорежим, `SSH_KEY=ключ.pub` пускает root по SSH. Диск, установленный с `START=tv` и `SSH_KEY=distro/.work/vm_key.pub`, берёт `INSTALLED=distro/.work/iso/iso-boot/target.raw distro/tests/vm-desktop.sh`.

**CI:** `.github/workflows/distro-iso.yml` — вручную, на `main` и на готовых PR с изменениями `distro/**`: сборка, размер, загрузка в QEMU/OVMF (`iso-boot.sh`). ISO как артефакт — для `main` и ручных запусков. Ручной запуск с `edition: desktop` собирает носитель Desktop: артефакт `kinolune-os-desktop-iso-…`, `publish-iso` и `os-readiness` его не берут.

## Команда дисков

```bash
cd distro/installer
go run ./cmd/alpha-installer disks             # кандидаты для установки
go run ./cmd/alpha-installer disks --all       # вместе с исключёнными и причинами
go run ./cmd/alpha-installer disks --json --smart
go run ./cmd/alpha-installer disks --record DIR   # снимок железа для баг-репорта (S/N и WWN скрыты)
go run ./cmd/alpha-installer disks --from DIR     # воспроизвести снимок
```

## Тесты

```bash
go vet ./... && go test ./...          # go test -run TestGolden -update — обновить эталоны дисков
```

В `internal/disks/testdata/` лежат 10 конфигураций железа. Каждая состоит из `lsblk.json`, свойств udev, файлов sysfs, `/proc/cmdline`, ответов `smartctl` и эталона `expected.txt`:

| Конфигурация | Что проверяет |
|---|---|
| `01-live-usb-nas` | live-USB, NVMe, SATA SSD, 2×HDD, loop и zram |
| `02-mdadm-reinstall` | mdadm RAID1 с btrfs, участник RAID на целом диске, прошлая установка на NVMe, флешка не смонтирована (`rd.live.ram`), SMART FAILED |
| `03-vm-virtio` | virtio без модели, загрузка с виртуального CD |
| `04-qemu-ci` | QEMU NVMe и 3 SATA HDD, как в DIST-008 |
| `05-windows-desktop` | OEM-Samsung с Windows (ESP, MSR), NTFS на Crucial |
| `06-n100-emmc` | eMMC с boot-областями, SD-карта, WD_BLACK |
| `07-usb-mix` | внешний HDD, пустой картридер, маленькая флешка, мост без модели, загрузка по UUID |
| `08-legacy-lsblk-sas` | старый формат lsblk (строки, `mountpoint`, без `path`), SAS, ZFS, LVM, LUKS, Micron с `_` |
| `09-dual-nvme-previous-install` | модель из sysfs при пустом lsblk, прошлая установка с разделом `media`, `root=live:/dev/sda1` |
| `10-workstation-host` | реальный снимок рабочей станции (S/N скрыты): диск с `/` исключается |

TUI (`internal/tui/tui_test.go`) тестируется прямыми вызовами `Update()` на снимках дисков из `internal/disks/testdata` и фейковом окружении: навигация и возврат назад, проверки полей, отказ от загрузочного и смонтированного диска, несовпадение и длина паролей, ввод имени диска, ошибка и повтор, сохранение файла ответов с хешем. Эталонные экраны 80×24 на uk/en/ru — `internal/tui/testdata/golden/` (`go test ./internal/tui -update` — обновить). Вид общий с управлением в терминале (`distro/console`, [описание](../../docs/design/console-tui-spec.md)): одна колонка из 80 знаков посередине, строка в фокусе инвертирована, цвет только у знаков состояния. Шрифт live-системы — Terminus: `ter-v16n`, на больших мониторах `ter-v24n` и `ter-v32n`. При сборке образа `TestFont` проверяет, что в нём есть каждый знак экранов `console-*`. Половинных блоков `▀▄` в Terminus нет, поэтому QR-код запасного ключа на экране компьютера рисуется крупнее, а если не помещается (меньше 42 строк или 112 знаков) — показывается только сам ключ.

Установка тестируется на фейковом runner (`internal/install/install_test.go`): `sfdisk`, `mkfs`, `mount`, `btrfs`, `bootc`/`podman`, `chpasswd`, `setfiles` не запускаются, а их результат эмулируется во временном каталоге. Тесты проверяют порядок команд, что ни одна команда не называет чужой диск, содержимое `/etc` и `@var`, `install.json` и отказы (загрузочный диск, смонтированный диск, раздел, нет `--yes`).

Сквозной тест в QEMU (UEFI/OVMF, виртуальный NVMe) — [`distro/tests/vm-install.sh`](../tests/vm-install.sh): установка по файлу ответов, загрузка установленного диска, проверки по SSH и `bootc upgrade --check` против реестра.
