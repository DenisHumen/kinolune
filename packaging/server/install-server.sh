#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Kinolune server: install, update or remove with one command (SRV-020,
# SRV-026, SRV-027).
#
#   curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker
#   curl -fsSL https://kinolune.com/install.sh | sh -s -- --service
#
# It says what it is going to do and asks before it starts. The address is a
# copy of packaging/server/install-server.sh in github.com/DenisHumen/kinolune.
#
# --docker (Linux, macOS with Docker Desktop)
#   - without Docker, on Debian, Ubuntu, Fedora, RHEL and relatives: installs
#     Docker Engine from Docker's own signed repository, on Arch from its
#     packages, and tries it with a real container; your user is not put into
#     the group `docker`, because that equals root;
#   - downloads the server image and starts the container `kinolune-server`
#     (again after every reboot), with the fewest rights it can have;
#   - keeps its data in the volume kinolune-server-data and the key of its
#     secrets apart from them, in kinolune-server-keys;
#   - lets it read (never change) the usual places of films: /mnt, /media,
#     /srv, /volume*, your home folder; or only the folders of --media.
# --service (Debian, Ubuntu, Fedora, Arch and relatives with systemd, x86_64
# or aarch64; asks for your password through sudo)
#   - downloads the `alpha-media` binary of the latest server release (GitHub
#     Releases, tag server-v*) and checks it against SHA256SUMS and, when
#     `cosign` is installed, the keyless signature of SHA256SUMS; its FFmpeg
#     (LGPL) and other libraries go to /usr/local/lib/kinolune-server;
#   - creates the system user `kinolune-server` (in the group of your home
#     folder, so that it can read films there), the data directory
#     /var/lib/kinolune-server and the systemd service kinolune-server;
#   - keeps the key of the server's secrets in /etc/kinolune-server/secrets.key
#     (root, readable by the service only), outside the data.
# With neither: Docker, if it is there, else the service.
# In both cases it opens the port for the home network only, if ufw or
# firewalld is active, waits until the server answers and prints the address
# of the page where the rest is done. Nothing is opened to the internet.
#
# Running it again updates the server and keeps the data. If the new version
# does not start, or the update is interrupted, the old server comes back with
# its data as they were; an install that fails leaves nothing. Options:
#
#   --media PATH       a folder with films; several times for several folders
#   --port N           port of the server, default 8487 or the next free one
#   --docker           install with Docker, and Docker itself if it is missing
#   --service          install as a system service, even if there is Docker
#   --version X.Y.Z    this server release instead of the latest
#   --from-file PATH   service: install from a downloaded
#                      kinolune-server-*.tar.gz or a bare alpha-media binary
#   --from-image REF   service: take the binary from a Docker image
#   --with-vaapi       service: also install VA-API drivers (Intel/AMD video)
#   --no-firewall      do not touch firewalld/ufw
#   --no-open          do not open the page in the browser
#   --uninstall        remove the server; keeps the data and the settings
#   --purge            with --uninstall: also delete all data
#   -y, --yes          do not ask
#   -h, --help         this help
#
# Environment: KINOLUNE_IMAGE (Docker image, default the latest release),
# KINOLUNE_NAME (container name, default kinolune-server), KINOLUNE_REPO
# (owner/name, default DenisHumen/kinolune), KINOLUNE_HEALTH_TIMEOUT (seconds
# to wait for the server, default 300).
#
# shellcheck disable=SC2329 # undo and «is it alive» functions go by name
set -eu

REPO=${KINOLUNE_REPO:-DenisHumen/kinolune}
SELF_URL=${KINOLUNE_INSTALLER_URL:-https://kinolune.com/install.sh}
SELF_URL_2=https://raw.githubusercontent.com/$REPO/main/packaging/server/install-server.sh
NAME=${KINOLUNE_NAME:-kinolune-server}
IMAGE_REPO=ghcr.io/denishumen/kinolune-server
SERVICE=kinolune-server
SVC_USER=kinolune-server
BIN=/usr/local/bin/alpha-media
# The C library of the program and our LGPL FFmpeg (media analysis, transcoding).
BUNDLE=/usr/local/lib/kinolune-server
UNIT=/etc/systemd/system/$SERVICE.service
SYSUSERS=/etc/sysusers.d/$SERVICE.conf
CONF_DIR=/etc/$SERVICE
ENV_FILE=$CONF_DIR/env
DATA_DIR=/var/lib/$SERVICE
STAMP=$CONF_DIR/installed-by
# Key of the server's secrets file (token signing key, family keys), kept
# out of $DATA_DIR so a copy of the data alone opens nothing (BUG-044).
# Owned by root, readable by the service group only.
SECRETS_KEY=$CONF_DIR/secrets.key
SECRETS_DROPIN=/etc/systemd/system/$SERVICE.service.d/secrets-key.conf
PORT=8487
FIREWALL_MARK=$CONF_DIR/firewall-port
# The working server during an update, until the new one answers.
OLD=/usr/local/lib/$SERVICE.before-update
# Home-network ranges, the same as the server's own filter (server/src/net.rs).
LAN4="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16"
LAN6="fc00::/7 fe80::/10"

mode=
media=
port_wanted=
open_page=1
planned=
version=
from_file=
from_image=
with_vaapi=
firewall=1
action=install
purge=
yes=

# ---------------------------------------------------------------- messages

locale=${LC_ALL:-${LC_MESSAGES:-${LANG:-C}}}
case $locale in
uk*) lang=uk ;;
ru*) lang=ru ;;
*) lang=en ;;
esac

# say "english" "русский" "українська"
say() {
    case $lang in
    ru) printf '%s\n' "$2" ;;
    uk) printf '%s\n' "$3" ;;
    *) printf '%s\n' "$1" ;;
    esac
}
step() { printf '==> '; say "$@"; }
die() {
    printf 'kinolune: ' >&2
    say "$@" >&2
    exit 1
}

usage() {
    if [ -f "$0" ]; then
        sed -n '4,/^set -eu$/p' "$0" | sed -e '/^set -eu$/d' -e '/^#\( shellcheck.*\)\{0,1\}$/{/shellcheck/d;}' -e 's/^# \{0,1\}//'
    else
        echo "Options: --media PATH, --port N, --docker, --service, --version X.Y.Z, --from-file PATH, --from-image REF, --with-vaapi, --no-firewall, --no-open, --uninstall [--purge], --yes."
        echo "Details: https://github.com/$REPO/blob/main/packaging/server/install-server.sh"
    fi
}

# ---------------------------------------------------------------- arguments

# Folders of --media, one per line.
add_media() {
    case $1 in
    /*) dir=$1 ;;
    *) dir=$(pwd)/$1 ;;
    esac
    [ -d "$dir" ] || die "there is no folder $1" "нет папки $1" "немає теки $1"
    case $dir in
    *[:,]*) die "a folder with ':' or ',' in its name cannot be used: $1" "папку с «:» или «,» в имени использовать нельзя: $1" "теку з «:» або «,» в імені використати не можна: $1" ;;
    esac
    media="$media$(cd "$dir" && pwd)
"
}

parse_args() {
    while [ $# -gt 0 ]; do
        case $1 in
        --media) add_media "${2:?}"; shift ;;
        --media=*) add_media "${1#*=}" ;;
        --port) port_wanted=${2:?}; shift ;;
        --port=*) port_wanted=${1#*=} ;;
        --docker) mode=docker ;;
        --service) mode=service ;;
        --no-open) open_page= ;;
        --planned) planned=1 ;; # internal: the plan was shown before sudo
        --version) version=${2:?}; shift ;;
        --version=*) version=${1#*=} ;;
        --from-file) from_file=${2:?}; shift ;;
        --from-file=*) from_file=${1#*=} ;;
        --from-image) from_image=${2:?}; shift ;;
        --from-image=*) from_image=${1#*=} ;;
        --with-vaapi) with_vaapi=1 ;;
        --no-firewall) firewall= ;;
        --uninstall) action=uninstall ;;
        --purge) purge=1 ;;
        -y | --yes) yes=1 ;;
        -h | --help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" "неизвестный параметр: $1 (см. --help)" "невідомий параметр: $1 (див. --help)" ;;
        esac
        shift
    done
}
# ---------------------------------------------------------------- questions

# Whether a person is at the terminal (also under `curl … | sh`).
has_tty() { [ -t 1 ] && (: < /dev/tty) 2>/dev/null; }

# ask "question": yes by default; without a terminal or with --yes, yes.
confirm() {
    [ -z "$yes" ] && has_tty || return 0
    printf '%s [Y/n] ' "$(say "$@")"
    read -r answer < /dev/tty || answer=n
    case $answer in
    '' | [YyДдТт]*) return 0 ;;
    *) return 1 ;;
    esac
}

# Runs a command as root: directly or through sudo.
as_root() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo -- "$@"; fi
}

# ---------------------------------------------------------------- port

# Something listens on port $1 of this computer.
port_busy() {
    rc=0
    curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$1/" || rc=$?
    [ "$rc" -ne 7 ]
}

# Sets $port for a new server: --port, else 8487 or the next free one.
pick_port() {
    port=${port_wanted:-$PORT}
    port_busy "$port" || return 0
    if curl -fsk --max-time 3 "https://127.0.0.1:$port/health" 2>/dev/null | grep -q '"service":"alpha-media"'; then
        die "another Kinolune server already runs on this computer (port $port). Open https://localhost:$port, or remove it first" \
            "на этом компьютере уже работает другой сервер Kinolune (порт $port). Откройте https://localhost:$port или сначала удалите его" \
            "на цьому комп’ютері вже працює інший сервер Kinolune (порт $port). Відкрийте https://localhost:$port або спершу видаліть його"
    fi
    [ -z "$port_wanted" ] || die "port $port is taken by another program. Choose another one: --port 8500" \
        "порт $port занят другой программой. Выберите другой: --port 8500" \
        "порт $port зайнятий іншою програмою. Виберіть інший: --port 8500"
    busy=$port
    while port_busy "$port"; do
        port=$((port + 1))
        [ "$port" -lt $((busy + 50)) ] || die "no free port near $busy; choose one: --port N" "рядом с $busy нет свободного порта; укажите свой: --port N" "поруч із $busy немає вільного порту; вкажіть свій: --port N"
    done
    say "Port $busy is taken by another program, so the server uses $port." \
        "Порт $busy занят другой программой, поэтому сервер займёт $port." \
        "Порт $busy зайнятий іншою програмою, тому сервер займе $port."
}

lan_address() {
    a=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1)
    if [ -z "$a" ] && [ "$(uname -s)" = Darwin ]; then
        a=$(ipconfig getifaddr "$(route -n get default 2>/dev/null | sed -n 's/.*interface: //p')" 2>/dev/null) || a=
    fi
    [ -n "$a" ] || a=$(hostname -I 2>/dev/null | cut -d ' ' -f 1) || a=
    echo "${a:-127.0.0.1}"
}

# ---------------------------------------------------------------- the end

# Waits for the server on $port; its /health answer lands in $health. $1: the
# function that says whether it still tries (a program that only falls over is
# not waited for), $2: seconds, by default five minutes: the first start of a
# new version may rebuild a large library on a slow computer.
wait_health() {
    health=
    i=0
    end=${2:-${KINOLUNE_HEALTH_TIMEOUT:-300}}
    while [ "$i" -lt "$end" ]; do
        health=$(curl -fsk --max-time 3 "https://127.0.0.1:$port/health" 2>/dev/null) || health=
        if printf '%s' "$health" | grep -q '"status":"ok"'; then
            return 0
        fi
        $1 || return 1
        i=$((i + 1))
        [ "$i" -ne 30 ] || say "  Still starting: a new version may have to prepare the library." "  Ещё запускается: новой версии бывает нужно подготовить медиатеку." "  Ще запускається: новій версії буває треба підготувати медіатеку."
        sleep 1
    done
    return 1
}

# The last lines: where to go on. $1: the program that prints a QR code,
# $2: the setup code, if known, $3: how to show it again.
finish() {
    addr=$(lan_address)
    page=
    curl -fsk --max-time 5 "https://127.0.0.1:$port/api/v1/web/info" >/dev/null 2>&1 && page=1
    echo
    if [ -n "$page" ]; then
        if printf '%s' "$health" | grep -q '"setup_required":true'; then
            say "Now open this page: choose folders, create your account, connect the apps." \
                "Теперь откройте страницу: выберите папки, создайте свой вход, подключите приложения." \
                "Тепер відкрийте сторінку: виберіть теки, створіть свій вхід, під’єднайте застосунки."
        else
            say "The page of your server:" "Страница вашего сервера:" "Сторінка вашого сервера:"
        fi
        echo
        say "  On this computer:  http://localhost:$port" "  На этом компьютере:    http://localhost:$port" "  На цьому комп’ютері:  http://localhost:$port"
        say "  On other devices:  http://$addr:$port" "  На других устройствах: http://$addr:$port" "  На інших пристроях:   http://$addr:$port"
        if [ -t 1 ]; then
            echo
            $1 qr "http://$addr:$port/" 2>/dev/null || true
        fi
    else
        # A release from before the page: the app does the rest.
        say "  Address:  https://$addr:$port  (home network only)" "  Адрес:    https://$addr:$port  (только домашняя сеть)" "  Адреса:   https://$addr:$port  (лише домашня мережа)"
    fi
    # No owner yet (/health "setup_required": true): from another device the
    # page and the app ask for the one-time setup code (ADR-0162, ADR-0203).
    if printf '%s' "$health" | grep -q '"setup_required":true'; then
        echo
        say "  Setup code: ${2:-$3}" "  Код настройки: ${2:-$3}" "  Код налаштування: ${2:-$3}"
        say "  It proves that the server is yours: the page or the app asks for it once." \
            "  Он подтверждает, что сервер ваш: страница или приложение спросит его один раз." \
            "  Він підтверджує, що сервер ваш: сторінка або застосунок запитає його один раз."
        say "  To show it again: $3" "  Показать снова: $3" "  Показати знову: $3"
    fi
    echo
    say "Open Kinolune on your phone or TV: the server will be found automatically." \
        "Откройте Kinolune на телефоне или ТВ — сервер найдётся сам." \
        "Відкрийте Kinolune на телефоні або ТБ — сервер знайдеться сам."
    [ -n "$page" ] && [ -n "$open_page" ] && has_tty && [ -z "${SSH_CONNECTION:-}" ] || return 0
    if [ "$(uname -s)" = Darwin ]; then
        open "http://localhost:$port" 2>/dev/null || true
    elif [ "$(id -u)" -ne 0 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v xdg-open >/dev/null 2>&1; then
        xdg-open "http://localhost:$port" >/dev/null 2>&1 || true
    fi
}

# ---------------------------------------------------------------- firewall

# `ufw status` needs root; its configuration does not.
ufw_active() {
    command -v ufw >/dev/null 2>&1 || return 1
    if [ "$(id -u)" -eq 0 ]; then
        ufw status 2>/dev/null | grep -q 'Status: active'
    else
        grep -q '^ENABLED=yes' /etc/ufw/ufw.conf 2>/dev/null
    fi
}

# Opens $port for the home network.
firewall_open() {
    [ -n "$firewall" ] || return 0
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        step "firewalld: opening $port/tcp and mDNS for the home network only" \
            "firewalld: открываю $port/tcp и mDNS только для домашней сети" \
            "firewalld: відкриваю $port/tcp і mDNS лише для домашньої мережі"
        for net in $LAN4 $LAN6; do
            fam=ipv4; case $net in *:*) fam=ipv6 ;; esac
            for pp in "$port/tcp" 5353/udp; do
                rule="rule family=$fam source address=$net port port=${pp%/*} protocol=${pp#*/} accept"
                as_root firewall-cmd -q --permanent --add-rich-rule="$rule" 2>/dev/null || true
            done
        done
        as_root firewall-cmd -q --reload
        echo "$port" > "$FIREWALL_MARK"
    elif ufw_active; then
        step "ufw: opening $port/tcp and mDNS for the home network only" \
            "ufw: открываю $port/tcp и mDNS только для домашней сети" \
            "ufw: відкриваю $port/tcp і mDNS лише для домашньої мережі"
        for net in $LAN4 $LAN6; do
            as_root ufw allow from "$net" to any port "$port" proto tcp comment "$SERVICE" >/dev/null
            as_root ufw allow from "$net" to any port 5353 proto udp comment "$SERVICE" >/dev/null
        done
        echo "$port" > "$FIREWALL_MARK"
    fi
}

firewall_close() {
    [ -n "$firewall" ] || return 0
    [ -r "$FIREWALL_MARK" ] || return 0
    port=$(cat "$FIREWALL_MARK")
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        for net in $LAN4 $LAN6; do
            fam=ipv4; case $net in *:*) fam=ipv6 ;; esac
            for pp in "$port/tcp" 5353/udp; do
                rule="rule family=$fam source address=$net port port=${pp%/*} protocol=${pp#*/} accept"
                as_root firewall-cmd -q --permanent --remove-rich-rule="$rule" 2>/dev/null || true
            done
        done
        as_root firewall-cmd -q --reload || true
    elif command -v ufw >/dev/null 2>&1; then
        for net in $LAN4 $LAN6; do
            as_root ufw delete allow from "$net" to any port "$port" proto tcp >/dev/null 2>&1 || true
            as_root ufw delete allow from "$net" to any port 5353 proto udp >/dev/null 2>&1 || true
        done
    fi
    rm -f "$FIREWALL_MARK"
}

# ---------------------------------------------------------------- undo

# An update can go wrong, and the light can go out. While something is being
# changed, $undo names the function that puts everything back; it runs on
# every way out of the script: an error, «no», Ctrl-C, a closed terminal.
undo=
work=
on_exit() {
    rc=$?
    trap - EXIT
    trap '' INT TERM HUP PIPE
    set +e
    if [ -n "$undo" ]; then
        run=$undo
        undo=
        $run
    fi
    [ -z "$work" ] || rm -rf "$work"
    exit "$rc"
}

# A newer server changes the databases when it starts, and an older one cannot
# always read them after that. So the files of the data directory itself
# (databases, keys, settings; not the cache) are copied before an update, and
# come back with the old server. What the failed version left goes to
# .failed-update until the next update, nothing is deleted.
# Both run as: sh -c "$KEEP_DATA" sh <data directory>, here or in a container.
# shellcheck disable=SC2016 # expands in the inner shell
KEEP_DATA='set -eu
cd "$1"
rm -rf .before-update .before-update.new .failed-update
need=1024
for f in *; do [ ! -f "$f" ] || need=$((need + $(wc -c < "$f") / 1024 + 4)); done
free=$(df -Pk . | { read -r _; read -r _ _ _ free _; echo "$free"; })
[ "$free" -gt "$need" ] || exit 28
mkdir -m 0700 .before-update.new
for f in *; do [ ! -f "$f" ] || cp -p "$f" .before-update.new/; done
mv .before-update.new .before-update'
# shellcheck disable=SC2016
BRING_BACK='set -eu
cd "$1"
rm -rf .before-update.new
[ -d .before-update ] || exit 0
mkdir -p -m 0700 .failed-update
for f in *; do [ ! -f "$f" ] || mv -f "$f" .failed-update/; done
for f in .before-update/*; do
    [ ! -f "$f" ] || ln "$f" "${f##*/}" 2>/dev/null || cp -p "$f" "${f##*/}"
done
rm -rf .before-update'
# shellcheck disable=SC2016
DROP_KEPT='rm -rf "$1/.before-update" "$1/.before-update.new"'

no_space_for_copy() {
    die "there is no room for a copy of the server's data, so nothing was updated. Free some space and run this command again" \
        "нет места для копии данных сервера, поэтому ничего не обновлено. Освободите место и повторите команду" \
        "немає місця для копії даних сервера, тому нічого не оновлено. Звільніть місце й повторіть команду"
}
old_is_back() {
    if wait_health "$1"; then
        say "Nothing is lost: the old one is back and works." "Ничего не потеряно: прежний сервер вернулся и работает." "Нічого не втрачено: попередній сервер повернувся і працює." >&2
    else
        say "The old one is back, but it does not answer yet." "Прежний сервер вернулся, но пока не отвечает." "Попередній сервер повернувся, але поки не відповідає." >&2
    fi
}

# ---------------------------------------------------------------- the computer

systemd_here() { [ "$(uname -s)" = Linux ] && [ -d /run/systemd/system ]; }

# $1: a field of /etc/os-release.
os_field() {
    [ -r /etc/os-release ] || return 0
    # shellcheck disable=SC1091
    (. /etc/os-release && eval "printf '%s' \"\${$1:-}\"")
}

nas_name() {
    if [ -e /etc/synoinfo.conf ]; then echo Synology
    elif [ -e /etc/unraid-version ]; then echo Unraid
    elif [ -e /etc/config/uLinux.conf ]; then echo QNAP
    fi
}

# What no option can help with.
computer_fits() {
    if [ -d /run/WSL ] || [ -n "${WSL_DISTRO_NAME:-}" ]; then
        die "this is Linux inside Windows (WSL): phones and TVs cannot reach a server in it. On Windows install the server as a Windows service: https://github.com/$REPO/blob/main/packaging/server/README.md, or run this command on a computer with Linux" \
            "это Linux внутри Windows (WSL): телефоны и телевизоры до сервера в нём не достучатся. В Windows поставьте сервер как службу Windows: https://github.com/$REPO/blob/main/packaging/server/README.md, или выполните команду на компьютере с Linux" \
            "це Linux усередині Windows (WSL): телефони й телевізори до сервера в ньому не дістануться. У Windows встановіть сервер як службу Windows: https://github.com/$REPO/blob/main/packaging/server/README.md, або виконайте команду на комп’ютері з Linux"
    fi
    case $(uname -m) in
    x86_64 | amd64) arch=x86_64 ;;
    aarch64 | arm64) arch=aarch64 ;;
    *) die "unsupported CPU $(uname -m): x86_64 and aarch64 only" "процессор $(uname -m) не поддерживается: только x86_64 и aarch64" "процесор $(uname -m) не підтримується: лише x86_64 та aarch64" ;;
    esac
    command -v curl >/dev/null 2>&1 || [ "$(id -u)" -eq 0 ] || die "curl is needed: install it and run this command again" "нужен curl: установите его и повторите команду" "потрібен curl: встановіть його й повторіть команду"
    ram=$(sed -n 's/^MemTotal: *\([0-9]*\) kB$/\1/p' /proc/meminfo 2>/dev/null) || ram=
    [ "${ram:-999999}" -ge 256000 ] || die "this computer has $((ram / 1024)) MB of memory; the server needs at least 256 MB, better 1 GB" \
        "у этого компьютера $((ram / 1024)) МБ памяти; серверу нужно хотя бы 256 МБ, лучше 1 ГБ" \
        "у цього комп’ютера $((ram / 1024)) МБ пам’яті; серверу потрібно щонайменше 256 МБ, краще 1 ГБ"
}

# At least $2 MB on the disk of folder $1 (or of the nearest one that exists).
need_space() {
    at=$1
    while [ -n "$at" ] && [ ! -d "$at" ]; do at=${at%/*}; done
    free=$(df -Pk "${at:-/}" 2>/dev/null | { read -r _; read -r _ _ _ free _; echo "$free"; }) || free=
    case $free in '' | *[!0-9]*) return 0 ;; esac
    [ "$free" -ge $(($2 * 1024)) ] || die "not enough space on the disk of ${at:-/}: $((free / 1024)) MB free, $2 MB needed. Nothing was changed" \
        "мало места на диске с ${at:-/}: свободно $((free / 1024)) МБ, нужно $2 МБ. Ничего не изменено" \
        "замало місця на диску з ${at:-/}: вільно $((free / 1024)) МБ, потрібно $2 МБ. Нічого не змінено"
}

find_distro() {
    distro=unknown
    for id in $(os_field ID) $(os_field ID_LIKE); do
        case $id in
        debian | ubuntu) distro=debian; break ;;
        fedora | rhel | centos) distro=fedora; break ;;
        arch | archarm) distro=arch; break ;;
        esac
    done
}

pkg_install() {
    case $distro in
    debian)
        # Another program may hold the package database: wait for it. A
        # broken repository of something else must not stop us.
        as_root env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=180 update -qq >/dev/null || true
        as_root env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get -o DPkg::Lock::Timeout=180 install -y -qq --no-install-recommends "$@" >/dev/null
        ;;
    fedora) as_root dnf install -y -q "$@" >/dev/null ;;
    arch)
        # Never -Sy on a computer in use: Arch does not support updating a part.
        sync=-S
        [ -e /var/lib/pacman/sync/core.db ] || sync=-Sy
        as_root pacman "$sync" --needed --noconfirm "$@" >/dev/null
        ;;
    *) return 1 ;;
    esac
}

# ---------------------------------------------------------------- Docker

DOCKER=docker
docker_exists() { command -v docker >/dev/null 2>&1 && docker container inspect "$1" >/dev/null 2>&1; }
label() { $DOCKER container inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null || true; }

# The program is there, but the service behind it does not run.
docker_stopped() { systemd_here && systemctl cat docker.service >/dev/null 2>&1 && ! systemctl -q is-active docker; }

# sudo is there for the steps that need it.
can_be_root() {
    [ "$(id -u)" -eq 0 ] || command -v sudo >/dev/null 2>&1 || die "this needs administrator rights, and there is no sudo here: run the command as root" \
        "нужны права администратора, а sudo здесь нет: выполните команду от root" \
        "потрібні права адміністратора, а sudo тут немає: виконайте команду від root"
}

# The Docker of this computer, not of another one.
docker_here() {
    host=${DOCKER_HOST:-$(docker context inspect -f '{{.Endpoints.docker.Host}}' 2>/dev/null)} || host=
    case $host in
    '' | unix://*) ;;
    *) die "your Docker is on another computer ($host). Run this command there, where the films are" \
        "ваш Docker на другом компьютере ($host). Выполните команду там, где лежат фильмы" \
        "ваш Docker на іншому комп’ютері ($host). Виконайте команду там, де лежать фільми" ;;
    esac
}

docker_ready() {
    if docker --version 2>/dev/null | grep -qi podman; then
        die "the docker command here is Podman. Use the system service instead: the same command with --service" \
            "команда docker здесь — это Podman. Поставьте сервер службой: та же команда с --service" \
            "команда docker тут — це Podman. Встановіть сервер службою: та сама команда з --service"
    fi
    case $(command -v docker) in
    /snap/*)
        [ "$action" = uninstall ] || die "this Docker is a snap: it cannot see folders outside your home. Remove it (sudo snap remove docker) and run this command again: it installs the usual one. Or use --service" \
            "этот Docker поставлен как snap: он не видит папки вне домашней. Удалите его (sudo snap remove docker) и повторите команду: она поставит обычный. Или используйте --service" \
            "цей Docker встановлено як snap: він не бачить теки поза домашньою. Видаліть його (sudo snap remove docker) і повторіть команду: вона встановить звичайний. Або скористайтеся --service"
        ;;
    esac
    docker_here
    why=$(docker info 2>&1 >/dev/null) && return 0
    if docker_stopped && [ "$action" = install ]; then
        confirm "Docker is installed but not running. Start it, now and with the computer?" \
            "Docker установлен, но не запущен. Запустить его сейчас и вместе с компьютером?" \
            "Docker встановлено, але не запущено. Запустити його зараз і разом із комп’ютером?" || exit 1
        can_be_root
        as_root systemctl enable --now docker >/dev/null 2>&1 || true
        why=$(docker info 2>&1 >/dev/null) && return 0
    fi
    case $why in
    *[Pp]ermission\ denied*)
        if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
            say "Your user may not use Docker directly: sudo may ask for your password." \
                "Вашему пользователю Docker напрямую недоступен: sudo может спросить пароль." \
                "Вашому користувачу Docker напряму недоступний: sudo може запитати пароль."
            sudo docker info >/dev/null 2>&1 && DOCKER='sudo docker' && return 0
        fi
        docker_stopped || die "your user may use neither Docker nor sudo. Ask the administrator of this computer to run the command" \
            "вашему пользователю недоступны ни Docker, ни sudo. Попросите администратора компьютера выполнить команду" \
            "вашому користувачу недоступні ні Docker, ні sudo. Попросіть адміністратора комп’ютера виконати команду"
        ;;
    esac
    if [ "$(uname -s)" = Darwin ]; then
        die "Docker is installed but not running. Start Docker Desktop, wait for \"Engine running\" and run this command again" \
            "Docker установлен, но не запущен. Откройте Docker Desktop, дождитесь «Engine running» и повторите команду" \
            "Docker встановлено, але не запущено. Відкрийте Docker Desktop, дочекайтеся «Engine running» і повторіть команду"
    fi
    die "Docker is installed but does not answer. What it says: sudo systemctl status docker" \
        "Docker установлен, но не отвечает. Что с ним: sudo systemctl status docker" \
        "Docker встановлено, але не відповідає. Що з ним: sudo systemctl status docker"
}

# A Docker that runs, but not where the films and the home network are.
docker_fits() {
    if $DOCKER info -f '{{range .SecurityOptions}}{{println .}}{{end}}' 2>/dev/null | grep -q 'name=rootless'; then
        die "this Docker is rootless: your devices would not find a server in it. Use the system service instead: the same command with --service" \
            "этот Docker работает без root (rootless): ваши устройства не найдут в нём сервер. Поставьте сервер службой: та же команда с --service" \
            "цей Docker працює без root (rootless): ваші пристрої не знайдуть у ньому сервер. Встановіть сервер службою: та сама команда з --service"
    fi
}

# A virtual machine runs the containers (Docker Desktop, Colima): the host
# network is the machine's, not this computer's.
docker_in_vm() {
    [ "${KINOLUNE_NETWORK:-}" != bridge ] || return 0
    [ "$(uname -s)" != Darwin ] || return 0
    $DOCKER info -f '{{.OperatingSystem}}' 2>/dev/null | grep -qi 'docker desktop'
}

# ---------------------------------------------------------------- Docker itself

DOCKER_SITE=https://download.docker.com/linux
DOCKER_KEY=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
DOCKER_PACKAGES="docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"

no_docker_for() {
    die "Docker cannot be installed by itself on ${1:-this system}. Install it by hand (https://docs.docker.com/engine/install/) and run this command again, or try --service" \
        "на ${1:-этой системе} Docker сам не поставится. Установите его вручную (https://docs.docker.com/engine/install/) и повторите команду или попробуйте --service" \
        "на ${1:-цій системі} Docker сам не встановиться. Встановіть його вручну (https://docs.docker.com/engine/install/) і повторіть команду або спробуйте --service"
}

# Whether Docker can be installed here; says what to do if not. Sets
# $docker_from (what the plan says) and, for Debian and Fedora, $docker_repo.
docker_installable() {
    if [ "$(uname -s)" = Darwin ]; then
        die "Docker is not installed. Install Docker Desktop from https://www.docker.com/products/docker-desktop/, start it and run this command again" \
            "Docker не установлен. Поставьте Docker Desktop с https://www.docker.com/products/docker-desktop/, запустите его и повторите команду" \
            "Docker не встановлено. Встановіть Docker Desktop з https://www.docker.com/products/docker-desktop/, запустіть його та повторіть команду"
    fi
    case $(nas_name) in
    Synology) die "install Container Manager from Package Center (it is Docker) and run this command again" "установите Container Manager из Центра пакетов (это и есть Docker) и повторите команду" "встановіть Container Manager із Центру пакетів (це і є Docker) і повторіть команду" ;;
    Unraid) die "turn Docker on in Settings → Docker and run this command again" "включите Docker в Settings → Docker и повторите команду" "увімкніть Docker у Settings → Docker і повторіть команду" ;;
    QNAP) die "install Container Station from App Center (it is Docker) and run this command again" "установите Container Station из App Center (это и есть Docker) и повторите команду" "встановіть Container Station з App Center (це і є Docker) і повторіть команду" ;;
    esac
    name=$(os_field PRETTY_NAME)
    systemd_here || no_docker_for "$name"
    [ ! -e /run/ostree-booted ] || no_docker_for "$name"
    can_be_root
    find_distro
    suite=
    case $distro in
    debian)
        case $(os_field ID) in
        debian) system=debian suite=$(os_field VERSION_CODENAME) ;;
        ubuntu) system=ubuntu suite=$(os_field VERSION_CODENAME) ;;
        *) # Mint, Pop!_OS, elementary and others name the system under them.
            system=ubuntu suite=$(os_field UBUNTU_CODENAME)
            [ -n "$suite" ] || { system=debian; suite=$(os_field DEBIAN_CODENAME); }
            ;;
        esac
        case $suite in
        '') no_docker_for "$name" ;;
        stretch | buster | bullseye | trusty | xenial | bionic | focal) too_old "$name" "Debian 12, Ubuntu 22.04" ;;
        esac
        docker_repo=$DOCKER_SITE/$system
        probe=$docker_repo/dists/$suite/Release
        ;;
    fedora)
        major=$(os_field VERSION_ID)
        major=${major%%.*}
        case $(os_field ID) in
        fedora) system=fedora; [ "$major" -ge 42 ] || too_old "$name" "Fedora 42" ;;
        rhel) system=rhel; [ "$major" -ge 9 ] || too_old "$name" "RHEL 9" ;;
        centos | rocky | almalinux) system=centos; [ "$major" -ge 9 ] || too_old "$name" "9" ;;
        *) no_docker_for "$name" ;;
        esac
        docker_repo=$DOCKER_SITE/$system
        probe=$docker_repo/$major/$arch/stable/repodata/repomd.xml
        ;;
    arch) docker_from=$(say "the packages of your system" "пакетов вашей системы" "пакетів вашої системи"); return 0 ;;
    *) no_docker_for "$name" ;;
    esac
    docker_from=$(say "Docker's own repository (download.docker.com, signed packages)" "официального репозитория Docker (download.docker.com, подписанные пакеты)" "офіційного репозиторію Docker (download.docker.com, підписані пакети)")
    # Packages of the system that Docker's own would push out: not ours to decide.
    clash=
    for p in docker.io docker-engine moby-engine podman-docker containerd runc; do
        if [ "$distro" = debian ]; then
            [ "$(dpkg-query -W -f '${db:Status-Status}' "$p" 2>/dev/null)" != installed ] || clash="$clash $p"
        else
            ! rpm -q "$p" >/dev/null 2>&1 || clash="$clash $p"
        fi
    done
    if [ -n "$clash" ]; then
        remove="apt remove"; [ "$distro" = debian ] || remove="dnf remove"
        die "installed packages stand in the way of Docker:$clash. If nothing needs them: sudo $remove$clash, then run this command again. Or use --service" \
            "Docker мешают установленные пакеты:$clash. Если они ничему не нужны: sudo $remove$clash, и повторите команду. Или используйте --service" \
            "Docker заважають встановлені пакети:$clash. Якщо вони нічому не потрібні: sudo $remove$clash, і повторіть команду. Або скористайтеся --service"
    fi
    answer=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 20 --retry 2 "$probe" 2>/dev/null) || answer=000
    case $answer in
    2*) ;;
    404) no_docker_for "$name" ;;
    *) die "cannot reach download.docker.com: check the internet connection and run this command again" \
        "нет связи с download.docker.com: проверьте интернет и повторите команду" \
        "немає зв’язку з download.docker.com: перевірте інтернет і повторіть команду" ;;
    esac
}

too_old() {
    die "$1 is too old: it gets no updates any more. Needed: $2 or newer" \
        "$1 слишком старая: для неё больше нет обновлений. Нужна $2 или новее" \
        "$1 застара: для неї більше немає оновлень. Потрібна $2 або новіша"
}

# Removes only what docker_install added.
docker_install_undo() {
    step "Docker did not start: removing it again" "Docker не заработал: убираю его" "Docker не запрацював: прибираю його" >&2
    case $distro in
    debian)
        # shellcheck disable=SC2086 # a list of packages
        as_root env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=180 purge -y -qq $DOCKER_PACKAGES >/dev/null 2>&1
        ;;
    fedora)
        # shellcheck disable=SC2086
        as_root dnf remove -y -q $DOCKER_PACKAGES >/dev/null 2>&1
        ;;
    arch)
        as_root systemctl disable --now docker.socket docker >/dev/null 2>&1
        as_root pacman -Rns --noconfirm docker >/dev/null 2>&1
        ;;
    esac
    # shellcheck disable=SC2086 # a list of files
    [ -z "$docker_added" ] || as_root rm -f $docker_added
    [ -n "$docker_had_data" ] || as_root rm -rf /var/lib/docker /var/lib/containerd /etc/docker
}

docker_install() {
    step "Installing Docker" "Устанавливаю Docker" "Встановлюю Docker"
    docker_added=
    docker_had_data=
    [ ! -e /var/lib/docker ] || docker_had_data=1
    [ ! -e /var/lib/containerd ] || docker_had_data=1
    undo=docker_install_undo
    case $distro in
    debian)
        if ! grep -rqs 'download\.docker\.com' /etc/apt/sources.list /etc/apt/sources.list.d; then
            fetch "$docker_repo/gpg" "$work/docker.asc"
            grep -q 'BEGIN PGP PUBLIC KEY' "$work/docker.asc" || die "download.docker.com answered with something else than its key: is there a login page in this network?" \
                "download.docker.com вместо ключа ответил чем-то другим: в этой сети есть страница входа?" \
                "download.docker.com замість ключа відповів чимось іншим: у цій мережі є сторінка входу?"
            if command -v gpg >/dev/null 2>&1; then
                gpg --homedir "$work" --batch --show-keys --with-colons "$work/docker.asc" 2>/dev/null | grep -q "^fpr:*$DOCKER_KEY:" ||
                    die "the key of Docker's repository is not the known one: not installing" "ключ репозитория Docker не тот, что известен: не устанавливаю" "ключ репозиторію Docker не той, що відомий: не встановлюю"
            fi
            printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: stable\nSigned-By: /etc/apt/keyrings/docker.asc\n' "$docker_repo" "$suite" > "$work/docker.sources"
            docker_added="/etc/apt/sources.list.d/docker.sources /etc/apt/keyrings/docker.asc"
            as_root install -d -m 0755 /etc/apt/keyrings
            as_root install -m 0644 "$work/docker.asc" /etc/apt/keyrings/docker.asc
            as_root install -m 0644 "$work/docker.sources" /etc/apt/sources.list.d/docker.sources
        fi
        ;;
    fedora)
        if ! grep -rqs 'download\.docker\.com' /etc/yum.repos.d; then
            fetch "$docker_repo/docker-ce.repo" "$work/docker-ce.repo"
            docker_added=/etc/yum.repos.d/docker-ce.repo
            as_root install -m 0644 "$work/docker-ce.repo" /etc/yum.repos.d/docker-ce.repo
        fi
        ;;
    esac
    packages=$DOCKER_PACKAGES
    [ "$distro" != arch ] || packages=docker
    # shellcheck disable=SC2086
    if ! pkg_install $packages; then
        [ "$distro" != arch ] || say "The list of packages may be old: sudo pacman -Syu, restart the computer and run this command again." \
            "Возможно, список пакетов устарел: sudo pacman -Syu, перезагрузите компьютер и повторите команду." \
            "Можливо, список пакетів застарів: sudo pacman -Syu, перезавантажте комп’ютер і повторіть команду." >&2
        die "Docker could not be installed: see the message above" "не удалось установить Docker: сообщение выше" "не вдалося встановити Docker: повідомлення вище"
    fi
    [ "$(id -u)" -eq 0 ] || DOCKER='sudo docker'
    if ! as_root systemctl enable --now docker >/dev/null 2>&1 || ! $DOCKER info >/dev/null 2>&1; then
        as_root journalctl -u docker --no-pager -n 15 >&2 || true
        die "Docker is installed but does not start: see the log above. After a system update a restart of the computer often helps" \
            "Docker установлен, но не запускается: журнал выше. После обновления системы часто помогает перезагрузка" \
            "Docker встановлено, але він не запускається: журнал вище. Після оновлення системи часто допомагає перезавантаження"
    fi
    undo=
}

# A real container, before anything depends on it.
docker_works() {
    undo=docker_install_undo
    if [ "$($DOCKER run --rm --network none --cap-drop ALL --entrypoint /bin/sh "$image" -c 'echo works' 2>"$work/check")" != works ]; then
        cat "$work/check" >&2
        die "Docker is installed, but a container does not run in it" "Docker установлен, но контейнер в нём не запускается" "Docker встановлено, але контейнер у ньому не запускається"
    fi
    undo=
    say "  Docker works." "  Docker работает." "  Docker працює."
}

# ---------------------------------------------------------------- the server in Docker

# The home folder and the group of the person, also under sudo.
person_home() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "$HOME"
    elif [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        getent passwd "$SUDO_USER" 2>/dev/null | cut -d : -f 6
    fi
}
person_group() {
    if [ "$(id -u)" -ne 0 ]; then
        id -g
    elif [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        id -g "$SUDO_USER" 2>/dev/null
    fi
}

usual_folders() {
    if [ "$(uname -s)" = Darwin ]; then
        set -- "$HOME" /Volumes
    else
        set -- /mnt /media /run/media /srv /volume[0-9]* "$(person_home)"
    fi
    for d in "$@"; do
        case $d in *[:,]*) continue ;; esac
        [ -d "$d" ] && printf '%s\n' "$d"
    done
    return 0
}

group_of() { stat -c %g "$1" 2>/dev/null || stat -f %g "$1"; }

docker_image() {
    cannot_download() {
        cat "$work/pull" >&2
        die "cannot download the server ($image): check the internet connection and the space on the disk, then run this command again${old:+. The old server works on}" \
            "не удалось скачать сервер ($image): проверьте интернет и место на диске и повторите команду${old:+. Прежний сервер работает}" \
            "не вдалося завантажити сервер ($image): перевірте інтернет і місце на диску та повторіть команду${old:+. Попередній сервер працює}"
    }
    if [ -n "${KINOLUNE_IMAGE:-}" ]; then
        image=$KINOLUNE_IMAGE
        $DOCKER pull -q "$image" >/dev/null 2>"$work/pull" || $DOCKER image inspect "$image" >/dev/null 2>&1 || cannot_download
        return 0
    fi
    image=$IMAGE_REPO:${version:-latest}
    $DOCKER pull -q "$image" >/dev/null 2>"$work/pull" || cannot_download
    # A release from before the web page: the newest build has it.
    if [ -z "$version" ] && [ "$($DOCKER image inspect -f '{{index .Config.Labels "app.kinolune.web-setup"}}' "$image" 2>/dev/null)" != 1 ]; then
        image=$IMAGE_REPO:edge
        $DOCKER pull -q "$image" >/dev/null 2>"$work/pull" || cannot_download
    fi
}

# Runs $2 on the data volume with the programs of image $1.
in_data() {
    $DOCKER run --rm --network none --cap-drop ALL --security-opt no-new-privileges -v "$NAME-data:/data" --entrypoint /bin/sh "$1" -c "$2" sh /data
}

# For wait_health: false when the server only falls over again and again.
docker_alive() {
    case $($DOCKER container inspect -f '{{.State.Status}} {{.RestartCount}}' "$NAME" 2>/dev/null) in
    running\ [012] | restarting\ [012] | created\ 0) return 0 ;;
    *) return 1 ;;
    esac
}

docker_undo() {
    if $DOCKER container inspect "$NAME-previous" >/dev/null 2>&1; then
        $DOCKER rm -f "$NAME" >/dev/null 2>&1 || true
        in_data "$($DOCKER container inspect -f '{{.Image}}' "$NAME-previous")" "$BRING_BACK" || true
        $DOCKER rename "$NAME-previous" "$NAME" || true
    elif [ -n "$old" ]; then
        in_data "$old_image" "$DROP_KEPT" || true
    else
        $DOCKER rm -f "$NAME" >/dev/null 2>&1 || true
        # shellcheck disable=SC2086 # volumes made a moment ago, or nothing
        [ -z "$new_volumes" ] || $DOCKER volume rm $new_volumes >/dev/null 2>&1 || true
        say "Nothing of the server is left on this computer." "На компьютере ничего от сервера не осталось." "На комп’ютері нічого від сервера не лишилося." >&2
        return 0
    fi
    $DOCKER update --restart unless-stopped "$NAME" >/dev/null 2>&1 || true
    $DOCKER start "$NAME" >/dev/null || true
    port=$(label "$NAME" app.kinolune.port)
    old_is_back docker_alive
}

# The last update was cut short (power, a closed window): finish it, if the
# new server works, or bring the old one back.
docker_recover() {
    [ "$(label "$NAME-previous" app.kinolune.installer)" = 1 ] || return 0
    if [ "$($DOCKER container inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = true ]; then
        port=$(label "$NAME" app.kinolune.port)
        if wait_health docker_alive 30; then
            in_data "$($DOCKER container inspect -f '{{.Image}}' "$NAME")" "$DROP_KEPT" || true
            $DOCKER rm -f "$NAME-previous" >/dev/null
            return 0
        fi
    fi
    step "The last update was interrupted: bringing the server back first" "Прошлое обновление прервалось: сначала возвращаю сервер" "Минуле оновлення перервалося: спершу повертаю сервер"
    docker_undo
}

docker_main() {
    FIREWALL_MARK=${XDG_CONFIG_HOME:-$HOME/.config}/$NAME/firewall-port
    if [ "$action" = uninstall ]; then
        if ! command -v docker >/dev/null 2>&1; then
            say "Kinolune server is not installed." "Сервер Kinolune не установлен." "Сервер Kinolune не встановлено."
            return 0
        fi
        docker_ready
        docker_uninstall
        return 0
    fi
    computer_fits
    work=$(mktemp -d)
    docker_from=
    old=
    if command -v docker >/dev/null 2>&1; then
        docker_ready
        docker_fits
        docker_recover
        need_space "$($DOCKER info -f '{{.DockerRootDir}}' 2>/dev/null)" 700
    else
        docker_installable
        need_space /var/lib/docker 2500
    fi
    if [ -z "$docker_from" ] && $DOCKER container inspect "$NAME" >/dev/null 2>&1; then
        project=$(label "$NAME" com.docker.compose.project.working_dir)
        [ -z "$project" ] || die "this server was started with Docker Compose; update it there: cd $project && docker compose pull && docker compose up -d" \
            "этот сервер запущен через Docker Compose; обновите его там: cd $project && docker compose pull && docker compose up -d" \
            "цей сервер запущено через Docker Compose; оновіть його там: cd $project && docker compose pull && docker compose up -d"
        [ "$(label "$NAME" app.kinolune.installer)" = 1 ] || die "a container named $NAME exists and is not ours: rename or remove it first" \
            "контейнер с именем $NAME уже есть, и он не наш: сначала переименуйте или удалите его" \
            "контейнер з іменем $NAME вже є, і він не наш: спершу перейменуйте або видаліть його"
        old=1
        [ -n "$media" ] || media=$(label "$NAME" app.kinolune.media | tr ':' '\n')
        old_port=$(label "$NAME" app.kinolune.port)
        if [ -z "$port_wanted" ] || [ "$port_wanted" = "$old_port" ]; then port=$old_port; else pick_port; fi
    else
        pick_port
        [ -n "$media" ] || media=$(usual_folders)
    fi
    [ -n "$media" ] || die "tell me where your films are: --media /path/to/films" "укажите, где ваши фильмы: --media /путь/к/фильмам" "вкажіть, де ваші фільми: --media /шлях/до/фільмів"

    if [ -z "$old" ]; then
        if [ -n "$docker_from" ]; then
            say "Docker is not installed. First it will be installed:" "Docker не установлен. Сначала будет установлен он:" "Docker не встановлено. Спершу буде встановлено його:"
            say "  - Docker Engine from $docker_from" "  - Docker Engine из $docker_from" "  - Docker Engine з $docker_from"
            say "  - it starts with the computer; sudo may ask for your password" "  - запускается вместе с компьютером; sudo может спросить пароль" "  - запускається разом із комп’ютером; sudo може запитати пароль"
        fi
        say "Kinolune server will be installed with Docker:" "Сервер Kinolune будет установлен через Docker:" "Сервер Kinolune буде встановлено через Docker:"
        say "  - container $NAME, starts with the computer" "  - контейнер $NAME, запускается вместе с компьютером" "  - контейнер $NAME, запускається разом із комп’ютером"
        say "  - data in the Docker volumes $NAME-data and $NAME-keys" "  - данные в томах Docker $NAME-data и $NAME-keys" "  - дані в томах Docker $NAME-data і $NAME-keys"
        say "  - it can read, but not change, these folders:" "  - он может читать, но не менять эти папки:" "  - він може читати, але не змінювати ці теки:"
        printf '%s\n' "$media" | sed -e '/^$/d' -e 's/^/      /'
        say "    (only your own: add  --media /path/to/films)" "    (только свои: добавьте  --media /путь/к/фильмам)" "    (лише свої: додайте  --media /шлях/до/фільмів)"
        say "  - only your home network can connect" "  - подключиться можно только из домашней сети" "  - під’єднатися можна лише з домашньої мережі"
        say "  Remove later: the same command with  --uninstall  at the end" "  Удалить потом: та же команда с  --uninstall  в конце" "  Видалити потім: та сама команда з  --uninstall  у кінці"
        # Nobody to ask: a program as big as Docker needs a plain yes.
        [ -z "$docker_from" ] || [ -n "$yes" ] || has_tty || die "nobody is here to answer: add --yes to agree" "некому ответить: добавьте --yes, чтобы согласиться" "нема кому відповісти: додайте --yes, щоб погодитися"
        confirm "Continue?" "Продолжить?" "Продовжити?" || exit 1
    fi
    [ -z "$docker_from" ] || docker_install
    step "Downloading the server" "Скачиваю сервер" "Завантажую сервер"
    docker_image
    [ -z "$docker_from" ] || docker_works

    # The container: no root, no capabilities, nothing writable but its data,
    # a read-only view of the media.
    set -- --restart unless-stopped --cap-drop ALL --security-opt no-new-privileges \
        --read-only --tmpfs /tmp \
        --log-opt max-size=10m --log-opt max-file=3 \
        -v "$NAME-data:/var/lib/kinolune-server" -v "$NAME-keys:/var/lib/kinolune-keys" \
        -e ALPHA_MEDIA_SECRETS_KEY_FILE=/var/lib/kinolune-keys/secrets.key -e ALPHA_MEDIA_SECRETS_KEY_CREATE=on \
        -e "ALPHA_MEDIA_NAME=$(uname -n | sed 's/\..*//')" \
        --label app.kinolune.installer=1 --label "app.kinolune.port=$port"
    # Where Docker keeps containers apart with SELinux, it would hide the
    # films, and relabelling the folders of a person is not ours to do.
    if $DOCKER info -f '{{.SecurityOptions}}' 2>/dev/null | grep -q 'name=selinux'; then
        set -- "$@" --security-opt label=disable
    fi
    if docker_in_vm; then
        # Behind the bridge the server cannot see its address at home, and
        # its announcement does not leave it: the page gives the address.
        set -- "$@" -p "$port:$PORT" -e "ALPHA_MEDIA_ADDRESS=$(lan_address):$port"
        slave=
    else
        set -- "$@" --network host -e "ALPHA_MEDIA_LISTEN=0.0.0.0:$port"
        slave=1
        if [ -e /dev/dri/renderD128 ]; then
            set -- "$@" --device /dev/dri --group-add "$(group_of /dev/dri/renderD128)"
        fi
    fi
    # Groups of the folders, so that the server reads what your user reads.
    roots=
    groups=" 0 "
    g=$(person_group) || g=
    [ -z "$g" ] || { groups="$groups$g "; set -- "$@" --group-add "$g"; }
    old_ifs=$IFS
    IFS='
'
    for d in $media; do
        [ -n "$d" ] || continue
        [ -d "$d" ] || { say "  skipping $d: it is gone" "  пропускаю $d: её больше нет" "  пропускаю $d: її більше немає"; continue; }
        # Disks plugged in later show up too, where the system shares its mounts.
        later=
        [ -z "$slave" ] || case $(findmnt -n -o PROPAGATION -T "$d" 2>/dev/null) in
        *shared* | *slave*) later=,bind-propagation=rslave ;;
        esac
        set -- "$@" --mount "type=bind,src=$d,dst=$d,readonly$later"
        roots="$roots${roots:+:}$d"
        g=$(group_of "$d")
        case $groups in
        *" $g "*) ;;
        *) groups="$groups$g "; set -- "$@" --group-add "$g" ;;
        esac
    done
    IFS=$old_ifs
    set -- "$@" -e "ALPHA_MEDIA_ROOTS=$roots" --label "app.kinolune.media=$roots"

    old_image=
    new_volumes=
    undo=docker_undo
    if [ -n "$old" ]; then
        step "Updating" "Обновляю" "Оновлюю"
        old_image=$($DOCKER container inspect -f '{{.Image}}' "$NAME")
        # If the power goes out from here on, the old server starts again
        # with the computer (a stopped container would not).
        $DOCKER update --restart always "$NAME" >/dev/null
        $DOCKER stop "$NAME" >/dev/null
        in_data "$old_image" "$KEEP_DATA" || no_space_for_copy
        $DOCKER rename "$NAME" "$NAME-previous"
    else
        step "Starting" "Запускаю" "Запускаю"
        for v in "$NAME-data" "$NAME-keys"; do
            $DOCKER volume inspect "$v" >/dev/null 2>&1 || new_volumes="$new_volumes $v"
        done
    fi
    $DOCKER create --name "$NAME" "$@" "$image" >/dev/null
    [ -z "$old" ] || $DOCKER update --restart no "$NAME-previous" >/dev/null
    if ! $DOCKER start "$NAME" >/dev/null || ! wait_health docker_alive; then
        $DOCKER logs --tail 30 "$NAME" >&2 || true
        [ -z "$old" ] || die "the new version did not start: see the log above" "новая версия не запустилась: журнал выше" "нова версія не запустилася: журнал вище"
        die "the server did not start: see the log above" "сервер не запустился: журнал выше" "сервер не запустився: журнал вище"
    fi
    undo=
    if [ -n "$old" ]; then
        $DOCKER rm "$NAME-previous" >/dev/null 2>&1 || true
        in_data "$image" "$DROP_KEPT" || true
        # The old version of the server would only take space now.
        [ "$old_image" = "$($DOCKER container inspect -f '{{.Image}}' "$NAME")" ] || $DOCKER image rm "$old_image" >/dev/null 2>&1 || true
    fi
    if [ -z "$old" ] && [ "$(uname -s)" = Linux ] && [ -n "$firewall" ]; then
        if ufw_active || { command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; }; then
            if [ "$(id -u)" -eq 0 ] || { has_tty && confirm "A firewall is on. Let your home network reach the server (sudo)?" "Включён брандмауэр. Открыть сервер для домашней сети (нужен sudo)?" "Увімкнено брандмауер. Відкрити сервер для домашньої мережі (потрібен sudo)?"; }; then
                mkdir -p "${FIREWALL_MARK%/*}"
                firewall_open
            else
                say "A firewall is on: other devices cannot connect until you allow port $port." \
                    "Включён брандмауэр: другие устройства не подключатся, пока вы не разрешите порт $port." \
                    "Увімкнено брандмауер: інші пристрої не під’єднаються, доки ви не дозволите порт $port."
                say "  For example: sudo ufw allow from 192.168.0.0/16 to any port $port proto tcp" "  Например: sudo ufw allow from 192.168.0.0/16 to any port $port proto tcp" "  Наприклад: sudo ufw allow from 192.168.0.0/16 to any port $port proto tcp"
            fi
        fi
    fi
    echo
    if [ -n "$old" ]; then say "Kinolune server is updated and running." "Сервер Kinolune обновлён и работает." "Сервер Kinolune оновлено, він працює."
    else say "Kinolune server is installed and running." "Сервер Kinolune установлен и работает." "Сервер Kinolune встановлено, він працює."; fi
    code=$($DOCKER exec "$NAME" cat /var/lib/kinolune-server/setup-code.txt 2>/dev/null | tr -d '[:space:]') || code=
    finish "$DOCKER exec $NAME alpha-media" "$code" "$DOCKER exec $NAME cat /var/lib/kinolune-server/setup-code.txt"
    if [ -n "$docker_from" ] && [ "$(id -u)" -ne 0 ]; then
        say "Docker works through sudo. Without sudo: sudo usermod -aG docker \$USER, then sign in again. It gives your user the full rights of root." \
            "Docker работает через sudo. Без sudo: sudo usermod -aG docker \$USER и войдите в систему заново. Это даёт вашему пользователю все права root." \
            "Docker працює через sudo. Без sudo: sudo usermod -aG docker \$USER і увійдіть у систему знову. Це дає вашому користувачу всі права root."
    fi
}

docker_uninstall() {
    if ! $DOCKER container inspect "$NAME" >/dev/null 2>&1 && [ -z "$purge" ]; then
        say "Kinolune server is not installed." "Сервер Kinolune не установлен." "Сервер Kinolune не встановлено."
        return 0
    fi
    if [ -n "$purge" ] && [ -z "$yes" ]; then
        has_tty || die "--purge deletes all data: add --yes to confirm" "--purge удаляет все данные: добавьте --yes для подтверждения" "--purge видаляє всі дані: додайте --yes для підтвердження"
        say "Delete ALL server data (library, accounts, settings)? Your films stay. Type yes:" \
            "Удалить ВСЕ данные сервера (медиатека, пользователи, настройки)? Фильмы останутся. Введите yes:" \
            "Видалити ВСІ дані сервера (медіатека, користувачі, налаштування)? Фільми залишаться. Введіть yes:"
        read -r answer < /dev/tty
        [ "$answer" = yes ] || exit 1
    fi
    project=$(label "$NAME" com.docker.compose.project.working_dir)
    [ -z "$project" ] || die "this server was started with Docker Compose; remove it there: cd $project && docker compose down" \
        "этот сервер запущен через Docker Compose; удалите его там: cd $project && docker compose down" \
        "цей сервер запущено через Docker Compose; видаліть його там: cd $project && docker compose down"
    step "Removing the Kinolune server" "Удаляю сервер Kinolune" "Видаляю сервер Kinolune"
    if $DOCKER container inspect "$NAME" >/dev/null 2>&1; then
        [ "$(label "$NAME" app.kinolune.installer)" = 1 ] || die "the container $NAME is not ours: not touching it" "контейнер $NAME не наш: не трогаю" "контейнер $NAME не наш: не чіпаю"
        $DOCKER stop "$NAME" >/dev/null
        $DOCKER rm "$NAME" >/dev/null
    fi
    $DOCKER rm -f "$NAME-previous" >/dev/null 2>&1 || true
    firewall_close
    if [ -n "$purge" ]; then
        $DOCKER volume rm "$NAME-data" "$NAME-keys" >/dev/null 2>&1 || true
        say "Removed, together with all data." "Удалено вместе со всеми данными." "Видалено разом з усіма даними."
    else
        say "Removed. Your library and accounts stay in the Docker volumes $NAME-data and $NAME-keys:" \
            "Удалено. Медиатека и пользователи остались в томах Docker $NAME-data и $NAME-keys:" \
            "Видалено. Медіатека й користувачі лишилися в томах Docker $NAME-data і $NAME-keys:"
        say "install again to get them back, or run with --uninstall --purge to delete them." \
            "установите снова, чтобы вернуть их, или запустите с --uninstall --purge, чтобы удалить." \
            "встановіть знову, щоб повернути їх, або запустіть з --uninstall --purge, щоб видалити."
    fi
    [ "$(uname -s)" = Darwin ] || say "Docker itself stays." "Сам Docker остаётся." "Сам Docker лишається."
}

# ---------------------------------------------------------------- which way

choose_mode() {
    if [ -z "$mode" ]; then
        if [ -n "$version$from_file$from_image$with_vaapi" ] || [ -e "$UNIT" ]; then
            mode=service
        elif docker_exists "$NAME"; then
            mode=docker
        elif [ "$(id -u)" -eq 0 ] && systemd_here; then
            # `curl … | sudo sh` has always meant the system service.
            mode=service
        elif command -v docker >/dev/null 2>&1; then
            mode=docker
        elif systemd_here; then
            mode=service
        else
            # A Mac, a NAS, a system without systemd: it says what to do.
            mode=docker
        fi
    fi
    if [ "$mode" = docker ]; then
        docker_main
        exit 0
    fi
}

# ---------------------------------------------------------------- service

service_plan() {
    [ "$action" = install ] && [ ! -e "$UNIT" ] && [ -z "$planned" ] || return 0
    say "Kinolune server will be installed as a system service:" "Сервер Kinolune будет установлен как системная служба:" "Сервер Kinolune буде встановлено як системну службу:"
    say "  - program $BIN, service $SERVICE (starts with the computer)" "  - программа $BIN, служба $SERVICE (запускается вместе с компьютером)" "  - програма $BIN, служба $SERVICE (запускається разом із комп’ютером)"
    say "  - data in $DATA_DIR, settings in $CONF_DIR" "  - данные в $DATA_DIR, настройки в $CONF_DIR" "  - дані в $DATA_DIR, налаштування в $CONF_DIR"
    say "  - its own user $SVC_USER: it reads your films and changes nothing" "  - отдельный пользователь $SVC_USER: он читает ваши фильмы и ничего не меняет" "  - окремий користувач $SVC_USER: він читає ваші фільми й нічого не змінює"
    say "  - only your home network can connect" "  - подключиться можно только из домашней сети" "  - під’єднатися можна лише з домашньої мережі"
    say "  Remove later: the same command with  -s -- --uninstall  after sh" "  Удалить потом: та же команда с  -s -- --uninstall  после sh" "  Видалити потім: та сама команда з  -s -- --uninstall  після sh"
    confirm "Continue?" "Продолжить?" "Продовжити?" || exit 1
}

service_as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        service_plan
        return 0
    fi
    can_be_root
    service_plan
    say "The system service needs administrator rights: sudo may ask for your password." \
        "Для системной службы нужны права администратора: sudo может спросить ваш пароль." \
        "Для системної служби потрібні права адміністратора: sudo може запитати ваш пароль."
    work=$(mktemp -d)
    self=$0
    if [ ! -f "$self" ]; then
        # Read from a pipe: the same script once more, as a file for sudo.
        self=$work/install.sh
        curl -fsSL "$SELF_URL" -o "$self" 2>/dev/null || curl -fsSL "$SELF_URL_2" -o "$self" 2>/dev/null || : > "$self"
        # The whole of it: the last line is there.
        tail -n 1 "$self" | grep -q '^{ main "$@"; exit; }$' || die "cannot download the installer: check the internet connection and run this command again" \
            "не удалось скачать установщик: проверьте интернет и повторите команду" \
            "не вдалося завантажити інсталятор: перевірте інтернет і повторіть команду"
    fi
    # sudo clears the environment: what concerns us goes along by name.
    sudo -- env LC_ALL="$locale" KINOLUNE_REPO="$REPO" KINOLUNE_INSTALLER_URL="$SELF_URL" \
        KINOLUNE_HEALTH_TIMEOUT="${KINOLUNE_HEALTH_TIMEOUT:-300}" WSL_DISTRO_NAME="${WSL_DISTRO_NAME:-}" \
        sh "$self" ${version:+--version "$version"} "$@" --service --planned
    exit 0
}

service_checks() {
    [ "$(uname -s)" = Linux ] || die "the system service is for Linux; on a Mac use --docker" \
        "системная служба — для Linux; на Mac используйте --docker" \
        "системна служба — для Linux; на Mac скористайтеся --docker"
    [ "$action" != uninstall ] || return 0
    computer_fits
    nas=$(nas_name)
    [ -z "$nas" ] || die "on $nas the server runs in Docker: the same command with --docker" "на $nas сервер работает в Docker: та же команда с --docker" "на $nas сервер працює в Docker: та сама команда з --docker"
    systemd_here || die "systemd is not running here, so there can be no system service. Use --docker" \
        "systemd здесь не работает, поэтому службу не поставить. Используйте --docker" \
        "systemd тут не працює, тому службу не встановити. Скористайтеся --docker"
    old_systemd=$(systemctl --version 2>/dev/null | sed -n '1s/^systemd \([0-9]*\).*/\1/p')
    [ "${old_systemd:-999}" -ge 247 ] || too_old "$(os_field PRETTY_NAME)" "Debian 11, Ubuntu 22.04"
    target=$arch-unknown-linux-musl
}

# ---------------------------------------------------------------- helpers

deps() {
    missing=
    for c in curl tar sha256sum; do command -v "$c" >/dev/null 2>&1 || missing=1; done
    [ -e /etc/ssl/certs/ca-certificates.crt ] || [ -e /etc/pki/tls/certs/ca-bundle.crt ] || missing=1
    if [ -n "$missing" ]; then
        step "Installing dependencies (curl, tar, CA certificates)" "Ставлю зависимости (curl, tar, сертификаты)" "Встановлюю залежності (curl, tar, сертифікати)"
        case $distro in
        debian) pkg_install curl ca-certificates tar coreutils ;;
        fedora) pkg_install curl ca-certificates tar coreutils ;;
        arch) pkg_install curl ca-certificates tar coreutils ;;
        *) die "install curl, tar and CA certificates, then run me again" "поставьте curl, tar и сертификаты и запустите снова" "встановіть curl, tar і сертифікати та запустіть знову" ;;
        esac
    fi
    if [ -n "$with_vaapi" ]; then
        step "Installing VA-API drivers" "Ставлю драйверы VA-API" "Встановлюю драйвери VA-API"
        case $distro in
        debian) pkg_install mesa-va-drivers va-driver-all || true ;;
        fedora) pkg_install mesa-va-drivers intel-media-driver libva-intel-driver || pkg_install mesa-va-drivers || true ;;
        arch) pkg_install libva-mesa-driver intel-media-driver || true ;;
        esac
    fi
}

# GitHub release downloads sometimes answer an error such as 618 jwt:expired
# that plain --retry does not repeat: retry every error where curl (7.71+) can.
fetch() {
    retry_all=
    curl --help all 2>/dev/null | grep -q -- '--retry-all-errors' && retry_all=--retry-all-errors
    # shellcheck disable=SC2086 # $retry_all is one option or nothing
    curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 5 $retry_all -o "$2" "$1"
}

latest_version() {
    curl -fsSL --proto '=https' --retry 3 "https://api.github.com/repos/$REPO/releases?per_page=100" 2>/dev/null |
        sed -n 's/.*"tag_name": *"server-v\([^"]*\)".*/\1/p' | head -n 1
}

# Puts alpha-media (and the systemd files when the source has them) in $work/pkg.
get_from_release() {
    [ -n "$version" ] || version=$(latest_version)
    [ -n "$version" ] || die "no server release (server-v*) found yet; use --from-image ghcr.io/denishumen/kinolune-server:edge or --from-file" \
        "выпуска сервера (server-v*) ещё нет; используйте --from-image ghcr.io/denishumen/kinolune-server:edge или --from-file" \
        "випуску сервера (server-v*) ще немає; скористайтеся --from-image ghcr.io/denishumen/kinolune-server:edge або --from-file"
    name=kinolune-server-$version-$target
    base=https://github.com/$REPO/releases/download/server-v$version
    step "Downloading Kinolune server $version ($target)" "Скачиваю сервер Kinolune $version ($target)" "Завантажую сервер Kinolune $version ($target)"
    fetch "$base/$name.tar.gz" "$work/$name.tar.gz"
    fetch "$base/SHA256SUMS" "$work/SHA256SUMS"
    if fetch "$base/SHA256SUMS.cosign.bundle" "$work/SHA256SUMS.cosign.bundle" 2>/dev/null; then
        if command -v cosign >/dev/null 2>&1; then
            cosign verify-blob --bundle "$work/SHA256SUMS.cosign.bundle" \
                --certificate-oidc-issuer https://token.actions.githubusercontent.com \
                --certificate-identity-regexp "^https://github.com/$REPO/\.github/workflows/server\.yml@" \
                "$work/SHA256SUMS" >/dev/null 2>&1 ||
                die "the signature of SHA256SUMS does not verify: not installing" "подпись SHA256SUMS не сходится: не устанавливаю" "підпис SHA256SUMS не збігається: не встановлюю"
            say "  signature of SHA256SUMS: ok (cosign)" "  подпись SHA256SUMS: в порядке (cosign)" "  підпис SHA256SUMS: гаразд (cosign)"
        else
            say "  cosign is not installed: checking SHA-256 only" "  cosign не установлен: проверяю только SHA-256" "  cosign не встановлено: перевіряю лише SHA-256"
        fi
    fi
    (cd "$work" && grep " $name.tar.gz\$" SHA256SUMS | sha256sum -c - >/dev/null) ||
        die "checksum of $name.tar.gz does not match: not installing" "контрольная сумма $name.tar.gz не сходится: не устанавливаю" "контрольна сума $name.tar.gz не збігається: не встановлюю"
    say "  SHA-256: ok" "  SHA-256: в порядке" "  SHA-256: гаразд"
    unpack "$work/$name.tar.gz"
}

unpack() {
    mkdir -p "$work/x" "$work/pkg"
    tar -xzf "$1" -C "$work/x"
    found=$(tar -tzf "$1" | grep -E '(^|/)alpha-media$' | head -n 1)
    [ -n "$found" ] && [ -f "$work/x/$found" ] || die "no alpha-media in $1" "в $1 нет alpha-media" "у $1 немає alpha-media"
    dir=$(dirname "$work/x/$found")
    cp "$work/x/$found" "$work/pkg/alpha-media"
    [ -d "$dir/kinolune-server" ] && cp -R "$dir/kinolune-server" "$work/pkg/bundle" || true
    [ -d "$dir/systemd" ] && cp "$dir/systemd/"* "$work/pkg/" || true
}

get_from_file() {
    [ -f "$from_file" ] || die "no such file: $from_file" "нет такого файла: $from_file" "немає такого файлу: $from_file"
    step "Installing from $from_file" "Устанавливаю из $from_file" "Встановлюю з $from_file"
    case $from_file in
    *.tar.gz | *.tgz) unpack "$from_file" ;;
    *) mkdir -p "$work/pkg"; cp "$from_file" "$work/pkg/alpha-media" ;;
    esac
}

get_from_image() {
    command -v docker >/dev/null 2>&1 || die "--from-image needs docker" "для --from-image нужен docker" "для --from-image потрібен docker"
    step "Taking the binary from the image $from_image" "Беру бинарник из образа $from_image" "Беру бінарник з образу $from_image"
    docker image inspect "$from_image" >/dev/null 2>&1 || docker pull -q "$from_image" >/dev/null
    cid=$(docker create "$from_image")
    mkdir -p "$work/pkg"
    docker cp "$cid:/usr/local/bin/alpha-media" "$work/pkg/alpha-media" >/dev/null
    # An image from before 2026-12-16 has a static program that needs nothing.
    docker cp "$cid:/usr/lib/kinolune-server" "$work/pkg/bundle" >/dev/null 2>&1 || true
    docker rm "$cid" >/dev/null
}

# The unit and sysusers files: from the package, from the script's own
# directory (a repository checkout) or from the repository at the release tag.
unit_files() {
    here=
    [ -f "$0" ] && here=$(cd "$(dirname "$0")" && pwd)
    for f in kinolune-server.service kinolune-server.sysusers; do
        [ -f "$work/pkg/$f" ] && continue
        if [ -n "$here" ] && [ -f "$here/systemd/$f" ]; then
            cp "$here/systemd/$f" "$work/pkg/$f"
        else
            ref=main
            [ -n "$version" ] && [ -z "$from_file$from_image" ] && ref=server-v$version
            fetch "https://raw.githubusercontent.com/$REPO/$ref/packaging/server/systemd/$f" "$work/pkg/$f"
        fi
    done
}

listen_port() {
    p=
    [ -r "$ENV_FILE" ] && p=$(sed -n 's/^ALPHA_MEDIA_LISTEN=.*:\([0-9][0-9]*\)[[:space:]]*$/\1/p' "$ENV_FILE" | tail -n 1)
    echo "${p:-$PORT}"
}

# ---------------------------------------------------------------- uninstall

# The service, the program and what was opened for it; not the data.
service_remove() {
    systemctl disable --now "$SERVICE" >/dev/null 2>&1 || true
    firewall_close
    rm -f "$UNIT" "$BIN" "$BIN.new" "$STAMP"
    rm -rf "$BUNDLE" "$BUNDLE.new" "/etc/systemd/system/$SERVICE.service.d" "$OLD"
    systemctl daemon-reload
    systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
}
service_purge() {
    rm -rf "$DATA_DIR" "$CONF_DIR" "$SYSUSERS"
    userdel "$SVC_USER" >/dev/null 2>&1 || true
}

service_uninstall() {
    if [ ! -e "$UNIT" ] && [ ! -e "$BIN" ] && [ -z "$purge" ]; then
        say "Kinolune server is not installed." "Сервер Kinolune не установлен." "Сервер Kinolune не встановлено."
        return 0
    fi
    if [ -n "$purge" ] && [ -z "$yes" ]; then
        if has_tty; then
            say "Delete ALL server data in $DATA_DIR (library database, settings, users)? Type yes:" \
                "Удалить ВСЕ данные сервера в $DATA_DIR (база медиатеки, настройки, пользователи)? Введите yes:" \
                "Видалити ВСІ дані сервера в $DATA_DIR (база медіатеки, налаштування, користувачі)? Введіть yes:"
            read -r answer < /dev/tty
            [ "$answer" = yes ] || exit 1
        else
            die "--purge deletes all data: add --yes to confirm" "--purge удаляет все данные: добавьте --yes для подтверждения" "--purge видаляє всі дані: додайте --yes для підтвердження"
        fi
    fi
    step "Removing the Kinolune server" "Удаляю сервер Kinolune" "Видаляю сервер Kinolune"
    service_remove
    if [ -n "$purge" ]; then
        service_purge
        say "Removed, together with all data." "Удалено вместе со всеми данными." "Видалено разом з усіма даними."
    else
        say "Removed. Your library and settings stay in $DATA_DIR and $CONF_DIR;" \
            "Удалено. Медиатека и настройки остались в $DATA_DIR и $CONF_DIR;" \
            "Видалено. Медіатека й налаштування лишилися в $DATA_DIR і $CONF_DIR;"
        say "install again to get them back, or run with --uninstall --purge to delete them." \
            "установите снова, чтобы вернуть их, или запустите с --uninstall --purge, чтобы удалить." \
            "встановіть знову, щоб повернути їх, або запустіть з --uninstall --purge, щоб видалити."
    fi
}

# ---------------------------------------------------------------- install

# For wait_health: false when the service only falls over again and again.
service_alive() {
    case $(systemctl show -p ActiveState --value "$SERVICE" 2>/dev/null) in
    failed | inactive) return 1 ;;
    esac
    restarts=$(systemctl show -p NRestarts --value "$SERVICE" 2>/dev/null) || restarts=0
    [ "${restarts:-0}" -lt 3 ]
}

# Puts the server back as it was before this run.
service_undo() {
    systemctl stop "$SERVICE" >/dev/null 2>&1 || true
    if [ ! -d "$OLD" ]; then
        rm -rf "$OLD.new"
        if [ -n "$old_version" ]; then
            sh -c "$DROP_KEPT" sh "$DATA_DIR" || true
            systemctl start "$SERVICE" || true
            port=$(listen_port)
            old_is_back service_alive
        else
            service_remove
            [ -n "$had_data" ] || service_purge
            say "Nothing of the server is left on this computer." "На компьютере ничего от сервера не осталось." "На комп’ютері нічого від сервера не лишилося." >&2
        fi
        return 0
    fi
    sh -c "$BRING_BACK" sh "$DATA_DIR" || true
    if [ -d "$OLD/bundle" ]; then
        rm -rf "$BUNDLE"
        mv "$OLD/bundle" "$BUNDLE" || true
    fi
    cp -p "$OLD/alpha-media" "$BIN.new" && mv -f "$BIN.new" "$BIN" || true
    cp -p "$OLD/unit" "$UNIT" || true
    [ ! -f "$OLD/env" ] || cat "$OLD/env" > "$ENV_FILE" || true
    [ ! -f "$OLD/stamp" ] || cp -p "$OLD/stamp" "$STAMP" || true
    rm -rf "$OLD"
    systemctl daemon-reload || true
    systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
    systemctl start "$SERVICE" || true
    port=$(listen_port)
    old_is_back service_alive
}

# The last update was cut short: finish it, if the new server works, or
# bring the old one back.
service_recover() {
    rm -rf "$OLD.new"
    [ -d "$OLD" ] || return 0
    port=$(listen_port)
    if systemctl -q is-active "$SERVICE" && wait_health service_alive 30; then
        rm -rf "$OLD"
        sh -c "$DROP_KEPT" sh "$DATA_DIR"
        return 0
    fi
    step "The last update was interrupted: bringing the server back first" "Прошлое обновление прервалось: сначала возвращаю сервер" "Минуле оновлення перервалося: спершу повертаю сервер"
    service_undo
}

# Copies the program and the settings of the working server to $OLD, complete
# or not at all; its libraries move there when the new ones are ready.
service_keep_old() {
    mkdir -m 0700 "$OLD.new"
    cp -p "$BIN" "$OLD.new/alpha-media"
    cp -p "$UNIT" "$OLD.new/unit"
    [ ! -f "$ENV_FILE" ] || cp -p "$ENV_FILE" "$OLD.new/env"
    [ ! -f "$STAMP" ] || cp -p "$STAMP" "$OLD.new/stamp"
    mv "$OLD.new" "$OLD"
}

service_install() {
    # Not /tmp: it is often memory, and the server is 130 MB unpacked.
    work=$(mktemp -d "/var/tmp/$SERVICE.XXXXXX")
    find_distro
    deps
    service_recover
    old_version=
    if [ -x "$BIN" ] && [ -e "$UNIT" ]; then
        old_version=$(sed -n 's/^install-server.sh //p' "$STAMP" 2>/dev/null) || old_version=
        [ -n "$old_version" ] || old_version=$("$BIN" --version 2>/dev/null | sed 's/.* //') || old_version=unknown
    fi
    had_data=
    [ ! -e "$DATA_DIR" ] || had_data=1
    # What can stop us stops us now, before anything is changed. A new server
    # on a taken port moves to the next free one; --port changes it.
    port=$(listen_port)
    new_port=
    if [ -z "$old_version" ] && [ "$port" = "$PORT" ] || [ -n "$port_wanted" ] && [ "$port_wanted" != "$port" ]; then
        pick_port
        [ "$port" = "$(listen_port)" ] || new_port=$port
    fi
    need_space /var/lib 500
    need_space /usr/local 300

    if [ -n "$from_file" ]; then
        get_from_file
    elif [ -n "$from_image" ]; then
        get_from_image
    else
        get_from_release
    fi
    unit_files
    chmod 0755 "$work/pkg/alpha-media"
    # Does it run here at all? With its own loader and libraries, from where
    # it was unpacked: the working server is not touched yet.
    loader=$work/pkg/bundle/lib/ld-musl.so.1
    if [ -f "$loader" ]; then
        chmod 0755 "$loader"
        new_version=$("$loader" --library-path "$work/pkg/bundle/lib" "$work/pkg/alpha-media" --version 2>/dev/null) || new_version=
    else
        new_version=$("$work/pkg/alpha-media" --version 2>/dev/null) || new_version=
    fi
    [ -n "$new_version" ] || die "the downloaded program does not run on this computer. Nothing was changed" "скачанная программа не запускается на этом компьютере. Ничего не изменено" "завантажена програма не запускається на цьому комп’ютері. Нічого не змінено"
    new_version=${new_version##* }
    # The program knows only its number, the release also «alpha.2».
    [ -z "$version" ] || [ -n "$from_file$from_image" ] || new_version=$version

    same=
    cmp -s "$work/pkg/alpha-media" "$BIN" && same=1

    undo=service_undo
    if [ -n "$old_version" ]; then
        step "Updating" "Обновляю" "Оновлюю"
        systemctl stop "$SERVICE"
        sh -c "$KEEP_DATA" sh "$DATA_DIR" || no_space_for_copy
        service_keep_old
    fi
    if [ -f "$loader" ]; then
        rm -rf "$BUNDLE.new"
        mkdir -p "${BUNDLE%/*}"
        cp -R "$work/pkg/bundle" "$BUNDLE.new"
        chown -R root:root "$BUNDLE.new"
        chmod -R u=rwX,go=rX "$BUNDLE.new"
        if [ -d "$BUNDLE" ]; then
            if [ -d "$OLD" ]; then mv "$BUNDLE" "$OLD/bundle"; else rm -rf "$BUNDLE"; fi
        fi
        mv "$BUNDLE.new" "$BUNDLE"
        command -v restorecon >/dev/null 2>&1 && restorecon -R "$BUNDLE" 2>/dev/null || true
    fi

    [ -n "$old_version" ] || step "Creating the user $SVC_USER and $DATA_DIR" "Создаю пользователя $SVC_USER и $DATA_DIR" "Створюю користувача $SVC_USER і $DATA_DIR"
    install -D -m 0644 "$work/pkg/kinolune-server.sysusers" "$SYSUSERS"
    if command -v systemd-sysusers >/dev/null 2>&1; then
        systemd-sysusers "$SYSUSERS" >/dev/null 2>&1
    else
        getent group "$SVC_USER" >/dev/null || groupadd --system "$SVC_USER"
        getent passwd "$SVC_USER" >/dev/null ||
            useradd --system --gid "$SVC_USER" --home-dir "$DATA_DIR" --shell /usr/sbin/nologin --comment "Kinolune media server" "$SVC_USER"
        for g in video render; do getent group "$g" >/dev/null && usermod -aG "$g" "$SVC_USER" || true; done
    fi
    install -d -m 0750 -o "$SVC_USER" -g "$SVC_USER" "$DATA_DIR"
    install -d -m 0750 -o root -g "$SVC_USER" "$CONF_DIR"
    if [ ! -e "$ENV_FILE" ]; then
        cat > "$ENV_FILE" <<'ENV'
# Kinolune server settings (alpha-media --help lists them all).
# Apply: sudo systemctl restart kinolune-server
#
# Address and port (default every interface, port 8487):
#ALPHA_MEDIA_LISTEN=0.0.0.0:8487
# Who may connect: lan (home network, default), local (this machine), any:
#ALPHA_MEDIA_CLIENTS=lan
# Log level: error, warn, info, debug:
#ALPHA_MEDIA_LOG=info
ENV
        chmod 0640 "$ENV_FILE"
        chgrp "$SVC_USER" "$ENV_FILE"
    fi

    if [ -n "$new_port" ]; then
        sed '/^ALPHA_MEDIA_LISTEN=/d' "$ENV_FILE" > "$work/env"
        echo "ALPHA_MEDIA_LISTEN=0.0.0.0:$new_port" >> "$work/env"
        cat "$work/env" > "$ENV_FILE"
    fi

    # Films in the home folder of whoever runs this: through the group of that
    # folder, which can read what the owner lets the group read, nothing more.
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        group=$(id -gn "$SUDO_USER" 2>/dev/null) || group=
        case $group in
        '' | root | wheel | sudo | docker) ;;
        *) usermod -aG "$group" "$SVC_USER" ;;
        esac
    fi
    # --media: the server must be able to open every folder on the way.
    if [ -n "$media" ]; then
        old_ifs=$IFS
        IFS='
    '
        for d in $media; do
            command -v setfacl >/dev/null 2>&1 || pkg_install acl || true
            up=${d%/*}
            while [ -n "$up" ]; do
                su -s /bin/sh "$SVC_USER" -c "test -x '$(printf %s "$up" | sed "s/'/'\\\\''/g")'" || setfacl -m "u:$SVC_USER:x" "$up" || true
                up=${up%/*}
            done
            setfacl -R -m "u:$SVC_USER:rX" "$d" 2>/dev/null ||
                say "  could not give the server access to $d" "  не удалось дать серверу доступ к $d" "  не вдалося дати серверу доступ до $d"
        done
        IFS=$old_ifs
    fi

    # The secrets key: made once, never replaced (the server cannot open its
    # secrets without it); the server moves an older data directory to it.
    if [ ! -s "$SECRETS_KEY" ]; then
        (umask 077 && od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$SECRETS_KEY.new" && echo >> "$SECRETS_KEY.new")
        chown root:"$SVC_USER" "$SECRETS_KEY.new"
        chmod 0640 "$SECRETS_KEY.new"
        mv -f "$SECRETS_KEY.new" "$SECRETS_KEY"
    fi
    install -d -m 0755 "${SECRETS_DROPIN%/*}"
    cat > "$SECRETS_DROPIN" <<DROPIN
# Written by install-server.sh (BUG-044): the key of the secrets file lives
# outside $DATA_DIR. Back it up apart from the data: without it the server
# cannot open its keys and devices must be paired again.
[Service]
Environment=ALPHA_MEDIA_SECRETS_KEY_FILE=$SECRETS_KEY
DROPIN
    chmod 0644 "$SECRETS_DROPIN"

    step "Installing the service $SERVICE" "Устанавливаю службу $SERVICE" "Встановлюю службу $SERVICE"
    install -m 0755 "$work/pkg/alpha-media" "$BIN.new"
    mv -f "$BIN.new" "$BIN"
    install -m 0644 "$work/pkg/kinolune-server.service" "$UNIT"
    printf 'install-server.sh %s\n' "$new_version" > "$STAMP"
    systemctl daemon-reload
    systemctl enable "$SERVICE" >/dev/null 2>&1
    systemctl start "$SERVICE"
    port=$(listen_port)

    step "Waiting for the server to answer" "Жду, пока сервер ответит" "Чекаю, поки сервер відповість"
    if ! wait_health service_alive; then
        journalctl -u "$SERVICE" --no-pager -n 30 >&2 || true
        [ -z "$old_version" ] || die "the new version did not start: see the log above" "новая версия не запустилась: журнал выше" "нова версія не запустилася: журнал вище"
        die "the server did not start: see the log above" "сервер не запустился: журнал выше" "сервер не запустився: журнал вище"
    fi
    undo=
    rm -rf "$OLD"
    sh -c "$DROP_KEPT" sh "$DATA_DIR"
    firewall_open

    echo
    if [ -n "$old_version" ] && [ "$old_version" != "$new_version" ]; then
        say "Kinolune server updated: $old_version -> $new_version." "Сервер Kinolune обновлён: $old_version -> $new_version." "Сервер Kinolune оновлено: $old_version -> $new_version."
    elif [ -n "$old_version" ] && [ -z "$same" ]; then
        say "Kinolune server updated ($new_version)." "Сервер Kinolune обновлён ($new_version)." "Сервер Kinolune оновлено ($new_version)."
    elif [ -n "$old_version" ]; then
        say "Kinolune server $new_version reinstalled (already up to date)." "Сервер Kinolune $new_version переустановлен (уже последняя версия)." "Сервер Kinolune $new_version перевстановлено (вже остання версія)."
    else
        say "Kinolune server $new_version is installed and running." "Сервер Kinolune $new_version установлен и работает." "Сервер Kinolune $new_version встановлено, він працює."
    fi
    say "  Data:     $DATA_DIR" "  Данные:   $DATA_DIR" "  Дані:     $DATA_DIR"
    say "  Key:      $SECRETS_KEY  (back it up apart from the data)" \
        "  Ключ:     $SECRETS_KEY  (храните копию отдельно от данных)" \
        "  Ключ:     $SECRETS_KEY  (зберігайте копію окремо від даних)"
    say "  Log:      journalctl -u $SERVICE -f" "  Журнал:   journalctl -u $SERVICE -f" "  Журнал:   journalctl -u $SERVICE -f"
    code_file=$DATA_DIR/setup-code.txt
    code=
    [ -r "$code_file" ] && code=$(tr -d '[:space:]' < "$code_file")
    finish "$BIN" "$code" "sudo cat $code_file"
}

# ---------------------------------------------------------------- start

main() {
    trap on_exit EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    trap 'exit 141' PIPE
    parse_args "$@"
    version=${version#server-v}
    version=${version#v}
    case $port_wanted in
    *[!0-9]*) die "--port needs a number" "--port: нужно число" "--port: потрібне число" ;;
    esac
    choose_mode
    service_checks
    service_as_root "$@"
    if [ "$action" = uninstall ]; then service_uninstall; else service_install; fi
}

# Everything above only names things: a download that is cut short does
# nothing. Keep this the last line.
{ main "$@"; exit; }
