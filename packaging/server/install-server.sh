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
#   - lets it read (never change) the folders of this computer, so that you
#     choose yours in the app: what other users of the computer may read. A
#     home folder closed to others gets one pass for the server (setfacl, on
#     the folder itself): what is private in it (.ssh, .gnupg) stays closed;
#   - or only the folders of --media.
# --service (Debian, Ubuntu, Fedora, Arch and relatives with systemd, x86_64
# or aarch64; asks for your password through sudo)
#   - downloads the `alpha-media` binary of the latest server release (GitHub
#     Releases, tag server-v*) and checks it against SHA256SUMS and, when
#     `cosign` is installed, the keyless signature of SHA256SUMS; its FFmpeg
#     (LGPL) and other libraries go to /usr/local/lib/kinolune-server;
#   - creates the system user `kinolune-server` (with the same pass to your
#     home folder as above; with --media: in your group), the data directory
#     /var/lib/kinolune-server and the systemd service kinolune-server;
#   - keeps the key of the server's secrets in /etc/kinolune-server/secrets.key
#     (root, readable by the service only), outside the data.
# With neither: Docker, if it is there, else the service.
# In both cases it opens the port for the home network only, if ufw or
# firewalld is active, waits until the server answers and prints the address
# of the page where the rest is done. Nothing is opened to the internet.
#
# Running it again updates the server and keeps the data; a server in a compose
# file of your own gets the new number there. If the new version
# does not start, or the update is interrupted, the old server comes back with
# its data as they were; an install that fails takes back what it added.
# Without a terminal to ask at, a first install needs --yes. Options:
#
#   --media PATH       the server gets only this folder instead of the whole
#                      computer; several times for several folders
#   --whole-computer   with an installed server: show it the whole computer
#                      too (an update does not do that by itself); with
#                      --media: the whole computer and these folders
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
#   --nightly on|off   the server updates itself at night when nobody uses it
#                      (systemd; only releases with our signature)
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
KEEPER_UNIT=/etc/systemd/system/$SERVICE-keeper.service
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
# What the server may see: its settings (SRV-028), and what was chosen.
FOLDERS_DROPIN=/etc/systemd/system/$SERVICE.service.d/folders.conf
CHOSEN=$CONF_DIR/whole-computer
PASSES=$CONF_DIR/passes
# The lists of rights that such folders had before, where they had one.
ACLS=$CONF_DIR/rights-before
NAMED=$CONF_DIR/media-folders
PORT=8487
# The firewall rules this script added, one per line.
FIREWALL_MARK=$CONF_DIR/firewall-port
# The working server during an update, until the new one answers: its program
# and settings, and its data. Both belong to root, so that a server somebody
# broke into cannot lead us anywhere with a link in its own folder.
OLD=/usr/local/lib/$SERVICE.before-update
KEPT=/var/lib/$SERVICE.before-update
# Home-network ranges, the same as the server's own filter (server/src/net.rs).
LAN4="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16"
LAN6="fc00::/7 fe80::/10"

mode=
media=
# 1: the whole computer, 0: only the folders of --media, empty: not said.
whole=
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
# What finish() has to know: a server that listens on this computer only, one
# behind Docker Desktop, and who may connect.
only_here=
in_vm=
clients=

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

# Whether $0 is this script. Under `curl … | sh` it is the word «sh», and a
# file of that name in the current folder is somebody else's program.
script_is_file() {
    case $0 in */*) ;; *) return 1 ;; esac
    [ -f "$0" ] && tail -n 1 "$0" | grep -q '^{ main "$@"; exit; }$'
}

usage() {
    if script_is_file; then
        sed -n '4,/^set -eu$/p' "$0" | sed -e '/^set -eu$/d' -e '/^#\( shellcheck.*\)\{0,1\}$/{/shellcheck/d;}' -e 's/^# \{0,1\}//'
    else
        echo "Options: --media PATH, --whole-computer, --port N, --docker, --service, --version X.Y.Z, --from-file PATH, --from-image REF, --with-vaapi, --no-firewall, --no-open, --nightly on|off, --uninstall [--purge], --yes."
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
    # Whoever runs this may be shut out of it, too: then as it was typed.
    media="$media$(cd "$dir" 2>/dev/null && pwd || printf '%s' "${dir%/}")
"
}

parse_args() {
    while [ $# -gt 0 ]; do
        case $1 in
        --media) add_media "${2:?}"; shift ;;
        --media=*) add_media "${1#*=}" ;;
        --whole-computer) whole=1 ;;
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
        --nightly) action=nightly; nightly=${2:?}; shift ;;
        --nightly=*) action=nightly; nightly=${1#*=} ;;
        --night-run) action=night ;; # internal: the timer of --nightly
        --uninstall) action=uninstall ;;
        --purge) purge=1 ;;
        -y | --yes) yes=1 ;;
        -h | --help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" "неизвестный параметр: $1 (см. --help)" "невідомий параметр: $1 (див. --help)" ;;
        esac
        shift
    done
    [ -z "$media" ] || whole=${whole:-0}
    case ${nightly:-on} in on | off) ;; *) die "--nightly is on or off" "--nightly: on или off" "--nightly: on або off" ;; esac
}

# ---------------------------------------------------------------- questions

# Whether a person is at the terminal (also under `curl … | sh`).
has_tty() { [ -t 1 ] && (: < /dev/tty) 2>/dev/null; }

# ask "question": yes by default. Nobody to ask: only --yes agrees.
confirm() {
    [ -z "$yes" ] || return 0
    has_tty || die "nobody is here to answer: add --yes to agree" "некому ответить: добавьте --yes, чтобы согласиться" "нема кому відповісти: додайте --yes, щоб погодитися"
    printf '%s [Y/n] ' "$(say "$@")"
    read -r answer < /dev/tty || answer=n
    case $answer in
    '' | [YyДдТт]*) return 0 ;;
    *) return 1 ;;
    esac
}

# sudo clears the environment, and without its proxy a computer behind one has
# no internet. By a file: a password in it must not show in the process list.
proxy_file=
keep_proxy() {
    for v in http_proxy https_proxy HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do
        eval "value=\${$v:-}"
        [ -n "$value" ] || continue
        proxy_file=$work/proxy
        (umask 077 && printf "%s='%s'; export %s\n" "$v" "$(printf %s "$value" | sed "s/'/'\\\\''/g")" "$v" >> "$proxy_file")
    done
}

# Runs a command as root: directly or through sudo.
as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif [ -n "$proxy_file" ]; then
        # shellcheck disable=SC2016 # expands in the inner shell
        sudo -- sh -c '. "$1"; shift; exec "$@"' sh "$proxy_file" "$@"
    else
        sudo -- "$@"
    fi
}

# ---------------------------------------------------------------- one at a time

# Two runs at once would undo each other. The lock is held by this process on
# the folder /etc, which is on every Linux and readable by everybody: there is
# no file that a power cut could leave behind.
lock_dir=
lock() {
    tries=0
    if command -v flock >/dev/null 2>&1; then
        exec 9< /etc
        until flock -n 9; do
            tries=$((tries + 1))
            [ "$tries" -lt 10 ] || already_running
            sleep 1
        done
        return 0
    fi
    # A Mac: a folder is made by one of two at once, too.
    boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || sysctl -n kern.boottime 2>/dev/null) || boot=
    try=/tmp/kinolune-installer.lock
    until mkdir "$try" 2>/dev/null; do
        if [ "$(cat "$try/boot" 2>/dev/null)" != "$boot" ] || ! ps -p "$(cat "$try/pid" 2>/dev/null || echo 0)" >/dev/null 2>&1; then
            # Left by a run that was killed; made a moment ago, it has a second.
            [ "$tries" -lt 2 ] || rm -rf "$try" 2>/dev/null || true
        fi
        tries=$((tries + 1))
        [ "$tries" -lt 10 ] || already_running
        sleep 1
    done
    lock_dir=$try
    printf '%s\n' "$boot" > "$try/boot"
    echo "$$" > "$try/pid"
}
unlock() {
    exec 9<&-
    [ -z "$lock_dir" ] || rm -rf "$lock_dir"
    lock_dir=
}
already_running() {
    die "this command is already running on this computer: wait until it ends. Nothing was changed" \
        "эта команда уже выполняется на этом компьютере: дождитесь, пока она закончит. Ничего не изменено" \
        "ця команда вже виконується на цьому комп’ютері: дочекайтеся, поки вона закінчить. Нічого не змінено"
}

# ---------------------------------------------------------------- port

# The address where this computer reaches its own server.
at=127.0.0.1
# A proxy of the network has nothing to do with this computer.
local_curl() { curl --noproxy '*' "$@"; }

# Something listens on port $1 of this computer.
port_busy() {
    rc=0
    local_curl -s -o /dev/null --max-time 2 "http://$at:$1/" || rc=$?
    [ "$rc" -ne 7 ]
}

# Sets $port for a new server: --port, else 8487 or the next free one.
pick_port() {
    port=${port_wanted:-$PORT}
    port_busy "$port" || return 0
    if local_curl -fsk --max-time 3 "https://$at:$port/health" 2>/dev/null | grep -q '"service":"alpha-media"'; then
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
    case $a in
    '') echo 127.0.0.1 ;;
    *:*) echo "[$a]" ;;
    *) echo "$a" ;;
    esac
}

# An address of a home network, the same ranges as in the server.
is_home() {
    case $1 in
    127.* | 10.* | 192.168.* | 169.254.* | 172.1[6-9].* | 172.2[0-9].* | 172.3[01].*) return 0 ;;
    '[::1]' | '['[Ff][CcDd]??:* | '['[Ff][Ee][89AaBb]?:*) return 0 ;;
    *) return 1 ;;
    esac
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
        health=$(local_curl -fsk --max-time 3 "https://$at:$port/health" 2>/dev/null) ||
            health=$(local_curl -fs --max-time 3 "http://$at:$port/health" 2>/dev/null) || health=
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
    # The browser we may open must not hold the lock.
    unlock
    addr=$(lan_address)
    here=localhost
    [ "$at" = 127.0.0.1 ] || here=$at
    # Who can open it from elsewhere: home, nobody (this computer has a public
    # address, and the server refuses those), or this computer only.
    from=home
    is_home "$addr" || [ "$clients" = any ] || from=nobody
    [ -z "$only_here" ] || from=here
    page=
    local_curl -fsk --max-time 5 "https://$at:$port/api/v1/web/info" >/dev/null 2>&1 && page=1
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
        say "  On this computer:  http://$here:$port" "  На этом компьютере:    http://$here:$port" "  На цьому комп’ютері:  http://$here:$port"
        if [ "$from" = home ]; then
            say "  On other devices:  http://$addr:$port" "  На других устройствах: http://$addr:$port" "  На інших пристроях:   http://$addr:$port"
            if [ -t 1 ]; then
                echo
                $1 qr "http://$addr:$port/" 2>/dev/null || true
            fi
        fi
    elif [ "$from" = home ]; then
        # A release from before the page: the app does the rest.
        say "  Address:  https://$addr:$port" "  Адрес:    https://$addr:$port" "  Адреса:   https://$addr:$port"
    else
        say "  Address on this computer:  https://$here:$port" "  Адрес на этом компьютере:  https://$here:$port" "  Адреса на цьому комп’ютері:  https://$here:$port"
    fi
    if [ "$from" = nobody ]; then
        echo
        say "This computer has an address on the internet ($addr), and the server refuses connections from the internet." \
            "У этого компьютера адрес в интернете ($addr), а подключения из интернета сервер отклоняет." \
            "У цього комп’ютера адреса в інтернеті ($addr), а з’єднання з інтернету сервер відхиляє."
        to=${addr#[}
        to=${to%]}
        say "To open the page from your own computer, run there:  ssh -L $port:$here:$port <user>@$to" \
            "Чтобы открыть страницу со своего компьютера, выполните на нём:  ssh -L $port:$here:$port <имя>@$to" \
            "Щоб відкрити сторінку зі свого комп’ютера, виконайте на ньому:  ssh -L $port:$here:$port <ім’я>@$to"
        say "and open http://localhost:$port while it runs." "и, пока она работает, откройте http://localhost:$port." "і, поки вона працює, відкрийте http://localhost:$port."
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
    if [ "$from" = home ]; then
        echo
        if [ -n "$in_vm" ]; then
            # Its announcement does not leave Docker Desktop.
            say "Open Kinolune on your phone or TV and give it the address above." \
                "Откройте Kinolune на телефоне или ТВ и введите адрес, который указан выше." \
                "Відкрийте Kinolune на телефоні або ТБ і введіть адресу, яку вказано вище."
        else
            say "Open Kinolune on your phone or TV: the server will be found automatically." \
                "Откройте Kinolune на телефоне или ТВ — сервер найдётся сам." \
                "Відкрийте Kinolune на телефоні або ТБ — сервер знайдеться сам."
        fi
    fi
    [ -n "$page" ] && [ -n "$open_page" ] && has_tty && [ -z "${SSH_CONNECTION:-}" ] || return 0
    if [ "$(uname -s)" = Darwin ]; then
        open "http://$here:$port" 2>/dev/null || true
    elif [ "$(id -u)" -ne 0 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v xdg-open >/dev/null 2>&1; then
        xdg-open "http://$here:$port" >/dev/null 2>&1 || true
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

# The firewall that is on: firewalld, ufw or nothing.
firewall_kind() {
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then echo firewalld
    elif ufw_active; then echo ufw
    fi
}

rich_rule() { # <net> <port> <protocol>
    fam=ipv4; case $1 in *:*) fam=ipv6 ;; esac
    printf '%s' "rule family=$fam source address=$1 port port=$2 protocol=$3 accept"
}

# fw <kind> has|add|delete <net> <port> <protocol>
fw() {
    case $1-$2 in
    firewalld-has) as_root firewall-cmd -q --permanent --query-rich-rule="$(rich_rule "$3" "$4" "$5")" 2>/dev/null ;;
    firewalld-add) as_root firewall-cmd -q --permanent --add-rich-rule="$(rich_rule "$3" "$4" "$5")" 2>/dev/null ;;
    firewalld-delete) as_root firewall-cmd -q --permanent --remove-rich-rule="$(rich_rule "$3" "$4" "$5")" 2>/dev/null ;;
    ufw-has) as_root ufw show added 2>/dev/null | grep -Eq "^ufw allow from $3 to any port $4 proto $5( .*)?\$" ;;
    ufw-add) as_root ufw allow from "$3" to any port "$4" proto "$5" comment "$SERVICE" >/dev/null ;;
    ufw-delete) as_root ufw delete allow from "$3" to any port "$4" proto "$5" >/dev/null 2>&1 ;;
    esac
}

# Opens $port for the home network. A rule that is there already belongs to
# the person: it is neither changed now nor removed later.
firewall_open() {
    [ -n "$firewall" ] || return 0
    kind=$(firewall_kind)
    [ -n "$kind" ] || return 0
    step "$kind: opening $port/tcp and mDNS for the home network only" \
        "$kind: открываю $port/tcp и mDNS только для домашней сети" \
        "$kind: відкриваю $port/tcp і mDNS лише для домашньої мережі"
    for net in $LAN4 $LAN6; do
        for pp in "$port tcp" "5353 udp"; do
            ! fw "$kind" has "$net" "${pp% *}" "${pp#* }" || continue
            echo "$kind $net $pp" | as_root tee -a "$FIREWALL_MARK" >/dev/null
            fw "$kind" add "$net" "${pp% *}" "${pp#* }" || true
        done
    done
    [ "$kind" != firewalld ] || as_root firewall-cmd -q --reload || true
}

# Removes the rules this script added, and no others.
firewall_close() {
    [ -n "$firewall" ] || return 0
    reload=
    for mark in "$FIREWALL_MARK" ${FIREWALL_MARK_OLD:+"$FIREWALL_MARK_OLD"}; do
        [ -r "$mark" ] || continue
        while read -r kind net p proto; do
            case $kind in
            firewalld) reload=1; fw firewalld delete "$net" "$p" "$proto" < /dev/null || true ;;
            ufw) fw ufw delete "$net" "$p" "$proto" < /dev/null || true ;;
            *[!0-9]* | '') ;;
            *) # Only the port, from before SRV-027: ours are the rules with our name.
                p=$kind
                for net in $LAN4 $LAN6; do
                    for pp in "$p tcp" "5353 udp"; do
                        if command -v firewall-cmd >/dev/null 2>&1; then
                            reload=1
                            fw firewalld delete "$net" "${pp% *}" "${pp#* }" < /dev/null || true
                        elif command -v ufw >/dev/null 2>&1 &&
                            as_root ufw show added 2>/dev/null < /dev/null | grep -Eq "^ufw allow from $net to any port ${pp% *} proto ${pp#* } comment '$SERVICE'\$"; then
                            fw ufw delete "$net" "${pp% *}" "${pp#* }" < /dev/null || true
                        fi
                    done
                done
                ;;
            esac
        done < "$mark"
        as_root rm -f "$mark"
    done
    [ -z "$reload" ] || as_root firewall-cmd -q --reload || true
}

# After the port changed: the old one is closed, the new one opened, if it was
# this script that opened it. Otherwise the person decided about the firewall.
firewall_move() {
    if [ -r "$FIREWALL_MARK" ] || [ -r "${FIREWALL_MARK_OLD:-/nowhere}" ]; then
        firewall_close
        firewall_open
    elif [ -n "$(firewall_kind)" ]; then
        firewall_hint
    fi
}

firewall_hint() {
    say "A firewall is on: other devices cannot connect until you allow port $port." \
        "Включён брандмауэр: другие устройства не подключатся, пока вы не разрешите порт $port." \
        "Увімкнено брандмауер: інші пристрої не під’єднаються, доки ви не дозволите порт $port."
    say "  For example: sudo ufw allow from 192.168.0.0/16 to any port $port proto tcp" "  Например: sudo ufw allow from 192.168.0.0/16 to any port $port proto tcp" "  Наприклад: sudo ufw allow from 192.168.0.0/16 to any port $port proto tcp"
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
    unlock
    exit "$rc"
}

# A newer server changes the databases when it starts, and an older one cannot
# always read them after that. So the files of the data directory itself
# (databases, keys, settings; not the cache) are copied before an update, and
# come back with the old server. What the failed version left goes to a
# .failed-update-<date> in the data directory; the last two of them stay.
#
# A copy is only for undoing: once a server has worked on the data after it
# was made, the data win and the copy is never put over them.
#
# Whatever touches the data directory runs as the user of the server, here or
# in a container: sh -c "$…" sh <data directory> [arguments].
# shellcheck disable=SC2016 # expands in the inner shell
PRUNE_FAILED='set -- "$1"/.failed-update-*
while [ $# -gt 2 ]; do rm -rf "$1"; shift; done'
# $2: the name for this one.
# shellcheck disable=SC2016
SET_ASIDE='set -eu
cd "$1"
mkdir -m 0700 "$2"
for f in *; do if [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ]; then mv "$f" "$2/"; fi; done'

failed_name() { echo ".failed-update-$(date +%Y%m%d-%H%M%S)"; }

# $1: how the copy failed.
no_copy() {
    [ "$1" = 28 ] || die "the server's data could not be copied, so nothing was updated: see the message above" \
        "не удалось скопировать данные сервера, поэтому ничего не обновлено: сообщение выше" \
        "не вдалося скопіювати дані сервера, тому нічого не оновлено: повідомлення вище"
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

need_curl() {
    die "curl is needed: install it and run this command again" "нужен curl: установите его и повторите команду" "потрібен curl: встановіть його й повторіть команду"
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
    # Root gets it with the service (deps).
    command -v curl >/dev/null 2>&1 || [ "$(id -u)" -eq 0 ] || need_curl
    ram=$(sed -n 's/^MemTotal: *\([0-9]*\) kB$/\1/p' /proc/meminfo 2>/dev/null) || ram=
    [ "${ram:-999999}" -ge 256000 ] || die "this computer has $((ram / 1024)) MB of memory; the server needs at least 256 MB, better 1 GB" \
        "у этого компьютера $((ram / 1024)) МБ памяти; серверу нужно хотя бы 256 МБ, лучше 1 ГБ" \
        "у цього комп’ютера $((ram / 1024)) МБ пам’яті; серверу потрібно щонайменше 256 МБ, краще 1 ГБ"
}

# At least $2 MB on the disk of folder $1 (or of the nearest one that exists).
need_space() {
    disk=$1
    while [ -n "$disk" ] && [ ! -d "$disk" ]; do disk=${disk%/*}; done
    free=$(df -Pk "${disk:-/}" 2>/dev/null | { read -r _; read -r _ _ _ free _; echo "$free"; }) || free=
    case $free in '' | *[!0-9]*) return 0 ;; esac
    [ "$free" -ge $(($2 * 1024)) ] || die "not enough space on the disk of ${disk:-/}: $((free / 1024)) MB free, $2 MB needed. Nothing was changed" \
        "мало места на диске с ${disk:-/}: свободно $((free / 1024)) МБ, нужно $2 МБ. Ничего не изменено" \
        "замало місця на диску з ${disk:-/}: вільно $((free / 1024)) МБ, потрібно $2 МБ. Нічого не змінено"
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

# ---------------------------------------------------------------- the person

# The name, the home folder and the group of the person, also under sudo.
# Nothing for root itself: it has no films, and nobody else is known.
person_name() {
    if [ "$(id -u)" -ne 0 ]; then
        id -un
    elif [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        echo "$SUDO_USER"
    fi
}
person_home() {
    if [ "$(id -u)" -ne 0 ]; then
        [ "$HOME" = / ] || echo "$HOME"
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

group_of() { stat -c %g "$1" 2>/dev/null || stat -f %g "$1"; }

# Group number $1 may be given to the server: it does not equal root.
harmless_group() {
    case $1 in '' | 0) return 1 ;; esac
    case $(getent group "$1" 2>/dev/null | cut -d : -f 1) in
    root | docker | wheel | sudo | admin | disk | lxd | incus | incus-admin | libvirt | shadow | kvm | podman) return 1 ;;
    esac
}

# ---------------------------------------------------------------- a pass to closed folders

# Many systems keep a home folder closed to every other user (0700), and the
# server is another user, on purpose: as yours it could read your ssh keys and
# speak to your key agent. So the folder itself, and nothing inside, gets one
# more entry in its list of rights: this user may look in. What is closed
# inside stays closed.
#
# $pass_user: who gets it (a name, or the number of the user in the container).
# $passes: the folders that have it from us, one per line; $passes_new: those
# of this run, to take back when it fails.
# $acls: «folder|its list of rights before us», one per line, where it had one.
# $pass_by: how the person runs setfacl here: sudo, root (there is no sudo) or
# off (it would let in somebody else, too); the server shows the command so.
pass_user=
passes=
passes_new=
acls=
pass_by=sudo
# The account of this computer that has the number of the user in the container.
namesake=
TMPFILES=

# Whether any other user may enter and list folder $1 by its ordinary rights.
# A folder with a list of rights shows other ones to stat.
may_look_in() {
    rights=$(getfacl -cpn "$1" 2>/dev/null) || rights=
    [ -n "$rights" ] || rights=$(stat -c %A "$1" 2>/dev/null | sed -n 's/^.......\(...\).*/other::\1/p')
    printf '%s\n' "$rights" | grep -q '^other::r.[xt]'
}

pass_number() {
    case $pass_user in *[!0-9]*) id -u "$pass_user" 2>/dev/null ;; *) echo "$pass_user" ;; esac
}

# The entry works: `chmod 700` leaves it in the list and holds it back.
has_pass() { # <folder> <number> <rights as a pattern>
    getfacl -cpn "$1" 2>/dev/null | sed -n "s/^user:$2:\(...\)[[:space:]]*\(#effective:\)\{0,1\}\(...\)\{0,1\}.*/\1 \3/p" |
        grep -q "^$3\( $3\| *\)\$"
}

# The entries of folder $1 that are held back like that, but of user $2, with
# the rights that really work: "user:1001:---,". setfacl lifts what holds them
# back, and somebody who was shut out would be let in together with us.
held_back() {
    getfacl -cpn "$1" 2>/dev/null |
        sed -n -e "/^user:$2:/d" -e 's/^\(user:[0-9]*:\|group:[0-9]*:\)...[[:space:]]*#effective:\(...\).*/\1\2/p' | tr '\n' ','
}

# The list of rights on the input as it works, without user $1.
working() {
    tr ',' '\n' | awk -F: -v n="$1" '
        { sub(/[ \t]*#.*/, "") }
        $1 == "mask" { m = $3; next }
        $0 == "" || $1 == "user" && $2 == n { next }
        { l[++i] = $0 }
        END {
            for (j = 1; j <= i; j++) {
                split(l[j], e, ":")
                if (m != "" && (e[1] == "group" || e[1] == "user" && e[2] != "")) {
                    o = ""
                    for (k = 1; k <= 3; k++) o = o (substr(m, k, 1) == "-" ? "-" : substr(e[3], k, 1))
                    l[j] = e[1] ":" e[2] ":" o
                }
                print l[j]
            }
        }' | sort
}

# As its owner, else as root.
on_folder() { # <folder> <command…>
    f=$1
    shift
    if [ "$(stat -c %u "$f")" = "$(id -u)" ]; then "$@"; else as_root "$@"; fi
}

give_pass() { # <folder> [rights]
    give=${2:-rx}
    case $give in rx) like=r.x ;; *) like=..x ;; esac
    n=$(pass_number) || return 1
    ! has_pass "$1" "$n" "$like" || return 0
    before=$(getfacl -cpn "$1" 2>/dev/null | sed -e 's/[[:space:]]*#.*//' -e '/^$/d' | tr '\n' ',') || before=
    on_folder "$1" setfacl -m "$(held_back "$1" "$n")u:$n:$give" "$1" 2>/dev/null && has_pass "$1" "$n" "$like" || return 1
    printf '%s\n' "$passes" | grep -qxF -- "$1" || {
        passes="$passes$1
"
        passes_new="$passes_new$1
"
        case $before in
        *mask::*) case $before in *"user:$n:"*) ;; *) acls="$acls$1|${before%,}
" ;; esac ;;
        esac
    }
}

# Takes back the passes to the folders in $1 (one per line). The list of rights
# is as it was; nobody gets more than works today.
take_passes() {
    n=$(pass_number) || return 0
    command -v setfacl >/dev/null 2>&1 || return 0
    printf '%s\n' "$1" | while IFS= read -r d; do
        [ -n "$d" ] && [ -d "$d" ] && [ ! -L "$d" ] || continue
        now=$(getfacl -cpn "$d" 2>/dev/null) || continue
        printf '%s\n' "$now" | grep -q "^user:$n:" || continue
        was=$(printf '%s\n' "$acls" | while IFS='|' read -r f a; do [ "$f" != "$d" ] || printf '%s\n' "$a"; done | head -n 1)
        if [ -n "$was" ] && [ "$(printf '%s\n' "$was" | working "$n")" = "$(printf '%s\n' "$now" | working "$n")" ]; then
            on_folder "$d" setfacl --set "$was" "$d" < /dev/null 2>/dev/null && continue
        fi
        held=$(held_back "$d" "$n")
        on_folder "$d" setfacl ${held:+-m "${held%,}"} -x "u:$n" "$d" < /dev/null 2>/dev/null || continue
        getfacl -cp "$d" 2>/dev/null | grep -Eq '^(user|group):[^:]|^default:' ||
            on_folder "$d" setfacl -b "$d" < /dev/null 2>/dev/null || true
    done
}

# Where the desktop mounts the disks of the person: a folder only they may
# enter, and udisks makes it when the first disk comes.
disks_folder() {
    [ -x /usr/libexec/udisks2/udisksd ] || [ -x /usr/lib/udisks2/udisksd ] || return 0
    who=$(person_name)
    [ -n "$who" ] || return 0
    case $who in *[!A-Za-z0-9_.-]*) return 0 ;; esac
    find_distro
    if [ "$distro" = debian ]; then echo "/media/$who"; else echo "/run/media/$who"; fi
}

# The home folder, the folders in $1 (one per line) and that of the disks. What
# does not work is said at the end, by looking (say_closed).
open_folders() {
    if ! command -v setfacl >/dev/null 2>&1; then
        find_distro
        pkg_install acl || true
        command -v setfacl >/dev/null 2>&1 ||
            say "  This computer has no program setfacl, which opens a closed folder to the server: install the package acl." \
                "  На этом компьютере нет программы setfacl, которая открывает серверу закрытую папку: установите пакет acl." \
                "  На цьому комп’ютері немає програми setfacl, яка відкриває серверу закриту теку: встановіть пакет acl."
    fi
    command -v sudo >/dev/null 2>&1 || pass_by=root
    if [ -n "$namesake" ]; then
        pass_by=off
        return 0
    fi
    n=$(pass_number) || n=0
    old_ifs=$IFS
    IFS='
'
    for d in $(person_home) $1; do
        [ ! -d "$d" ] || may_look_in "$d" || give_pass "$d" || true
    done
    IFS=$old_ifs
    disks=$(disks_folder)
    [ -n "$disks" ] || return 0
    command -v systemd-tmpfiles >/dev/null 2>&1 && command -v setfacl >/dev/null 2>&1 || return 0
    # /run is memory: the rule makes the folder again after every start, the
    # way udisks makes it, with the pass in it.
    who=${disks##*/}
    [ -e "$TMPFILES" ] || tmpfiles_new=1
    made=
    if [ ! -e "$disks" ] || grep -qs '^# The folder is ours' "$TMPFILES"; then made=1; fi
    {
        echo "# Written by install-server.sh of Kinolune: the server may read the disks"
        echo "# that $who plugs in. Its --uninstall removes this file."
        [ -z "$made" ] || echo "# The folder is ours: --uninstall removes it, if it is empty."
        case $disks in /run/*) echo "d /run/media 0755 root root -" ;; esac
        echo "d $disks 0750 root root -"
        echo "a+ $disks - - - - u:$who:rx,u:$n:rx,m::rx"
    } > "$work/tmpfiles"
    { as_root install -D -m 0644 "$work/tmpfiles" "$TMPFILES" &&
        as_root systemd-tmpfiles --create "$TMPFILES" >/dev/null 2>&1; } ||
        say "  Disks that you plug in may stay closed to the server: no administrator rights." \
            "  Диски, которые вы подключите, могут остаться закрыты для сервера: нет прав администратора." \
            "  Диски, які ви під’єднаєте, можуть лишитися закритими для сервера: немає прав адміністратора."
}
tmpfiles_new=
# Groups that the service left in this run (leave_groups).
left=

# After this run failed: what it opened is closed again.
close_new() {
    take_passes "$passes_new"
    [ -z "$tmpfiles_new" ] || close_disks
    passes_new=
    tmpfiles_new=
}

close_disks() {
    [ -n "$TMPFILES" ] && [ -e "$TMPFILES" ] || return 0
    d=$(sed -n 's/^a+ \(\/[^ ]*\) .*/\1/p' "$TMPFILES")
    ours_too=
    ! grep -q '^# The folder is ours' "$TMPFILES" || ours_too=1
    as_root rm -f "$TMPFILES" || true
    take_passes "$d"
    [ -z "$ours_too" ] || [ -z "$d" ] || as_root rmdir "$d" 2>/dev/null || true
}

# Says which folder the server cannot open although it was meant to, and what
# to do: the server knows, and shows the same in the app. $1: folders, one per
# line; $2: its program; the rest: a command that runs another one as the server.
say_closed() {
    list=$1
    prog=$2
    shift 2
    printf '%s\n' "$list" | sort -u | while IFS= read -r d; do
        [ -n "$d" ] && [ -d "$d" ] || continue
        ! "$@" ls "$d/" < /dev/null >/dev/null 2>&1 || continue
        how=$("$@" "$prog" closed "$d" < /dev/null 2>/dev/null) || how=
        echo
        say "The server is not allowed to read $d: its films will not be found." \
            "Серверу не разрешено читать $d: фильмы оттуда не найдутся." \
            "Серверу не дозволено читати $d: фільми звідти не знайдуться."
        if [ "$how" = disk ]; then
            say "This disk or network folder is connected for one user only. Connect it so that others may read it (for a disk with FAT, exFAT or NTFS: the mount option umask=022), then run this command again." \
                "Этот диск или сетевая папка подключены только для одного пользователя. Подключите их так, чтобы читать могли и другие (для диска с FAT, exFAT или NTFS — параметр монтирования umask=022), и повторите команду." \
                "Цей диск або мережеву теку під’єднано лише для одного користувача. Під’єднайте їх так, щоб читати могли й інші (для диска з FAT, exFAT чи NTFS — параметр монтування umask=022), і повторіть команду."
        elif [ -n "$how" ]; then
            say "To let it in, run this in a terminal; the films will appear by themselves:" \
                "Чтобы впустить его, выполните это в терминале; фильмы появятся сами:" \
                "Щоб впустити його, виконайте це в терміналі; фільми з’являться самі:"
            printf '      %s\n' "$how"
        elif [ -n "$namesake" ]; then
            say_namesake
        else
            say "Let other users of the computer read this folder, or name the folder with films itself: end the command with  --media /path/to/films" \
                "Разрешите другим пользователям компьютера читать эту папку или укажите саму папку с фильмами: закончите команду на  --media /путь/к/фильмам" \
                "Дозвольте іншим користувачам комп’ютера читати цю теку або вкажіть саму теку з фільмами: закінчіть команду на  --media /шлях/до/фільмів"
        fi
    done
}

say_namesake() {
    say "  - closed folders stay closed: the server in Docker has the number $IMAGE_USER, and here it belongs to the account $namesake, which would be let in too. For films in a closed folder end the command with  --service  or  --media /path/to/films" \
        "  - закрытые папки останутся закрыты: у сервера в Docker номер $IMAGE_USER, а здесь он принадлежит пользователю $namesake, и тот получил бы доступ тоже. Если фильмы в закрытой папке, закончите команду на  --service  или  --media /путь/к/фильмам" \
        "  - закриті теки лишаться закритими: у сервера в Docker номер $IMAGE_USER, а тут він належить користувачу $namesake, і той отримав би доступ теж. Якщо фільми в закритій теці, закінчіть команду на  --service  або  --media /шлях/до/фільмів"
}

# An installed server sees more than before only when the person says so.
# $1: what was chosen before: 1, 0 or nothing (from before SRV-028).
ask_whole() {
    [ -z "$whole" ] || return 0
    whole=$1
    [ -z "$whole" ] || return 0
    if [ -z "$yes" ] && has_tty; then
        say "New: the server can show you all folders of this computer, and you choose yours in the app. It reads what other users of the computer may read, changes nothing, and private things (.ssh) stay closed." \
            "Новое: сервер может показать все папки этого компьютера, а свои вы выберете в приложении. Он читает то, что открыто другим пользователям компьютера, ничего не меняет, личное (.ssh) остаётся закрытым." \
            "Нове: сервер може показати всі теки цього комп’ютера, а свої ви виберете в застосунку. Він читає те, що відкрито іншим користувачам комп’ютера, нічого не змінює, особисте (.ssh) лишається закритим."
        printf '%s [y/N] ' "$(say "Show the server the whole computer?" "Показать серверу весь компьютер?" "Показати серверу весь комп’ютер?")"
        read -r answer < /dev/tty || answer=n
        case $answer in [YyДдТт]*) whole=1 ;; *) whole=0 ;; esac
    else
        say "The server sees the same folders as before. To choose any folder of this computer in the app, end the command with  --whole-computer" \
            "Сервер видит те же папки, что и раньше. Чтобы выбирать в приложении любую папку компьютера, закончите команду на  --whole-computer" \
            "Сервер бачить ті самі теки, що й раніше. Щоб вибирати в застосунку будь-яку теку комп’ютера, закінчіть команду на  --whole-computer"
    fi
}

# What the plan says about the whole computer.
say_whole() {
    say "  - it can read, but not change, what other users of this computer may read: you choose your folders in the app" \
        "  - он может читать, но не менять то, что открыто другим пользователям этого компьютера: свои папки вы выберете в приложении" \
        "  - він може читати, але не змінювати те, що відкрито іншим користувачам цього комп’ютера: свої теки ви виберете в застосунку"
    home=$(person_home)
    if [ -n "$namesake" ]; then
        say_namesake
    elif [ -z "$home" ]; then
        say "  - you are root: closed home folders of people stay closed. For yours, run the command from your own account" \
            "  - вы root: закрытые домашние папки людей останутся закрыты. Чтобы открыть свою, выполните команду от своего имени" \
            "  - ви root: закриті домашні теки людей лишаться закритими. Щоб відкрити свою, виконайте команду від свого імені"
    elif [ "$(uname -s)" = Linux ] && ! may_look_in "$home"; then
        say "  - your home folder $home is closed to others: the server gets a pass to it; what is private inside (.ssh, .gnupg) stays closed" \
            "  - ваша домашняя папка $home закрыта для других: сервер получит в неё пропуск; личное внутри (.ssh, .gnupg) останется закрытым" \
            "  - ваша домашня тека $home закрита для інших: сервер отримає до неї перепустку; особисте всередині (.ssh, .gnupg) лишиться закритим"
    fi
    say "    (only some folders: add  --media /path/to/films)" "    (только некоторые папки: добавьте  --media /путь/к/фильмам)" "    (лише деякі теки: додайте  --media /шлях/до/фільмів)"
}

# ---------------------------------------------------------------- Docker

DOCKER=docker
label() { $DOCKER container inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null || true; }
exists() { $DOCKER container inspect "$1" >/dev/null 2>&1; }
ours() { [ "$(label "$1" app.kinolune.installer)" = 1 ]; }
# $1: a field of the container $2.
of() { $DOCKER container inspect -f "{{$1}}" "$2" 2>/dev/null || true; }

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
# The keys that sign Docker's packages, as files: comparing needs no gpg.
DOCKER_DEB_SHA256=1500c1f56fa9e26b9b8f42452a553675796ade0807cdce11975eb98170b3a570
DOCKER_RPM_SHA256=e6c650e0700b1bf4868b693b30761b926844befc8a0acb7ac0dd9b1faf1b7423
DOCKER_PACKAGES="docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"

no_docker_for() {
    die "Docker cannot be installed by itself on ${1:-this system}. Install it by hand (https://docs.docker.com/engine/install/) and run this command again, or try --service" \
        "на ${1:-этой системе} Docker сам не поставится. Установите его вручную (https://docs.docker.com/engine/install/) и повторите команду или попробуйте --service" \
        "на ${1:-цій системі} Docker сам не встановиться. Встановіть його вручну (https://docs.docker.com/engine/install/) і повторіть команду або спробуйте --service"
}

installed() {
    case $distro in
    debian) [ "$(dpkg-query -W -f '${db:Status-Status}' "$1" 2>/dev/null)" = installed ] ;;
    arch) pacman -Qq "$1" >/dev/null 2>&1 ;;
    *) rpm -q "$1" >/dev/null 2>&1 ;;
    esac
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
    # A containerd.io or docker-ce without the command docker serves something
    # else (Kubernetes): installing would update and restart it.
    for p in docker.io docker-engine moby-engine podman-docker containerd runc containerd.io docker-ce; do
        ! installed "$p" || clash="$clash $p"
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

# Removes only what docker_install added: these packages were not here before,
# and neither were these folders.
docker_install_undo() {
    step "Docker was not installed completely: removing what was added" "Docker не установился до конца: убираю то, что добавлено" "Docker не встановився до кінця: прибираю те, що додано" >&2
    # A folder with settings from before keeps them: remove, not purge.
    how=remove
    case " $docker_dirs " in *" /etc/docker "*" /etc/containerd "*) how=purge ;; esac
    if [ -n "$docker_new" ]; then
        # A socket that outlives its package would keep the next try from starting.
        as_root systemctl disable --now docker.socket docker >/dev/null 2>&1
        case $distro in
        debian)
            # shellcheck disable=SC2086 # a list of packages
            as_root env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=180 "$how" -y -qq $docker_new >/dev/null 2>&1
            ;;
        fedora)
            # Without its dependencies: one of them can be protected
            # (selinux-policy), and then dnf removes nothing at all.
            # shellcheck disable=SC2086
            as_root dnf remove -y -q --setopt=clean_requirements_on_remove=False $docker_new >/dev/null 2>&1
            ;;
        arch)
            as_root pacman -Rs --noconfirm docker >/dev/null 2>&1
            ;;
        esac
        as_root systemctl daemon-reload >/dev/null 2>&1
        as_root systemctl reset-failed docker.socket docker >/dev/null 2>&1
    fi
    # shellcheck disable=SC2086 # a list of files
    [ -z "$docker_added" ] || as_root rm -f $docker_added
    # shellcheck disable=SC2086 # a list of folders
    [ -z "$docker_dirs" ] || as_root rm -rf $docker_dirs
}

# The downloaded key is the known one: $1 the file, $2 its SHA-256.
docker_key() {
    [ "$(sha256sum < "$1" | cut -d ' ' -f 1)" = "$2" ] ||
        die "download.docker.com answered with something else than its known key: is there a login page in this network? Docker was not installed. You can install it by hand (https://docs.docker.com/engine/install/) or use --service" \
            "download.docker.com ответил не тем ключом, который известен: в этой сети есть страница входа? Docker не установлен. Можно поставить его вручную (https://docs.docker.com/engine/install/) или использовать --service" \
            "download.docker.com відповів не тим ключем, який відомий: у цій мережі є сторінка входу? Docker не встановлено. Можна встановити його вручну (https://docs.docker.com/engine/install/) або скористатися --service"
}

# The package manager can get docker-ce already: the repository was added
# before, and it is not switched off.
docker_repo_works() {
    case $distro in
    debian)
        grep -rqs 'download\.docker\.com' /etc/apt/sources.list /etc/apt/sources.list.d || return 1
        as_root env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=180 update -qq >/dev/null 2>&1 || true
        LC_ALL=C apt-cache policy docker-ce 2>/dev/null | grep -q 'Candidate: [0-9]'
        ;;
    fedora)
        grep -rqs 'download\.docker\.com' /etc/yum.repos.d || return 1
        as_root dnf -q repoquery --available docker-ce 2>/dev/null < /dev/null | grep -q docker-ce
        ;;
    esac
}

docker_install() {
    step "Installing Docker" "Устанавливаю Docker" "Встановлюю Docker"
    packages=$DOCKER_PACKAGES
    [ "$distro" != arch ] || packages=docker
    docker_added=
    docker_new=
    for p in $packages; do installed "$p" || docker_new="$docker_new $p"; done
    docker_dirs=
    for d in /etc/docker /etc/containerd /var/lib/docker /var/lib/containerd; do
        [ -e "$d" ] || docker_dirs="$docker_dirs $d"
    done
    undo=docker_install_undo
    if [ "$distro" != arch ] && ! docker_repo_works; then
        # Files of the person with these names (switched off) stay as they are.
        file=docker
        for f in /etc/apt/sources.list.d/docker.sources /etc/apt/keyrings/docker.asc /etc/yum.repos.d/docker-ce.repo /etc/pki/rpm-gpg/docker.asc; do
            [ ! -e "$f" ] || file=kinolune-docker
        done
        fetch "$docker_repo/gpg" "$work/docker.asc"
        if [ "$distro" = debian ]; then
            docker_key "$work/docker.asc" "$DOCKER_DEB_SHA256"
            key=/etc/apt/keyrings/$file.asc
            list=/etc/apt/sources.list.d/$file.sources
            printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: stable\nSigned-By: %s\n' "$docker_repo" "$suite" "$key" > "$work/list"
        else
            docker_key "$work/docker.asc" "$DOCKER_RPM_SHA256"
            key=/etc/pki/rpm-gpg/$file.asc
            list=/etc/yum.repos.d/$file-ce.repo
            fetch "$docker_repo/docker-ce.repo" "$work/docker-ce.repo"
            # dnf takes the key we have checked, not one from the network.
            sed -e "s|^gpgkey=.*|gpgkey=file://$key|" -e 's/^gpgcheck=.*/gpgcheck=1/' "$work/docker-ce.repo" > "$work/list"
            [ "$file" = docker ] || sed 's/^\[docker-ce/[kinolune-docker-ce/' "$work/list" > "$work/list2"
            [ "$file" = docker ] || mv -f "$work/list2" "$work/list"
        fi
        docker_added="$list $key"
        as_root install -d -m 0755 "${key%/*}"
        as_root install -m 0644 "$work/docker.asc" "$key"
        as_root install -m 0644 "$work/list" "$list"
    fi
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

# The user of the server in its image.
IMAGE_USER=10001

# The whole computer: every folder of / at its own path, but those of the
# system (their sockets and settings are nobody's films). Docker Desktop shares
# fewer folders with its virtual machine.
whole_folders() {
    if [ "$(uname -s)" = Darwin ]; then
        set -- "$HOME" /Volumes
    elif [ -n "$in_vm" ]; then
        set -- /mnt /media /srv "$(person_home)"
    else
        set -- /*
    fi
    for d in "$@"; do
        case $d in
        *:* | /bin | /boot | /cdrom | /dev | /efi | /etc | /lib | /lib32 | /lib64 | /libx32 | /lost+found | /nix | /ostree | /proc | /root | /run | /sbin | /snap | /swap | /sys | /sysroot | /tmp | /usr | /var) continue ;;
        esac
        # A link that leads to a disk may lead nowhere tomorrow, and the
        # container would not start; the disk is shown at its own place.
        # Image-based systems keep the folders of people in /var.
        [ ! -L "$d" ] || case $(readlink -f "$d") in /var/*) ;; *) continue ;; esac
        [ -d "$d" ] && printf '%s\n' "$d"
    done
    # Desktops mount disks here; it is in memory and may come later.
    [ "$(uname -s)" = Darwin ] || [ -n "$in_vm" ] || echo /run/media
}

# Folder $1 where the container has it: with /home leading to /var/home only
# /home is mounted (Fedora Silverblue, Bazzite).
shown_at() {
    for t in /*; do
        [ -L "$t" ] || continue
        real=$(readlink -f "$t")
        case $1 in
        "$real"/*)
            printf '%s\n' "$t${1#"$real"}"
            return 0
            ;;
        esac
    done
    printf '%s\n' "$1"
}

docker_image() {
    cannot_download() {
        cat "$work/pull" >&2
        proxy_hint
        die "cannot download the server ($image): check the internet connection and the space on the disk, then run this command again${old:+. The old server works on}" \
            "не удалось скачать сервер ($image): проверьте интернет и место на диске и повторите команду${old:+. Прежний сервер работает}" \
            "не вдалося завантажити сервер ($image): перевірте інтернет і місце на диску та повторіть команду${old:+. Попередній сервер працює}"
    }
    proxy_hint() {
        [ -z "${http_proxy:-}${https_proxy:-}${HTTPS_PROXY:-}${all_proxy:-}${ALL_PROXY:-}" ] || say "This computer uses a proxy, and Docker needs to be told about it on its own: https://docs.docker.com/engine/daemon/proxy/" \
            "Этот компьютер выходит в интернет через прокси, а Docker нужно указать его отдельно: https://docs.docker.com/engine/daemon/proxy/" \
            "Цей комп’ютер виходить в інтернет через проксі, а Docker треба вказати його окремо: https://docs.docker.com/engine/daemon/proxy/" >&2
    }
    if [ -n "${KINOLUNE_IMAGE:-}" ]; then
        image=$KINOLUNE_IMAGE
        $DOCKER pull -q "$image" >/dev/null 2>"$work/pull" || $DOCKER image inspect "$image" >/dev/null 2>&1 || cannot_download
        return 0
    fi
    image=$IMAGE_REPO:${version:-latest}
    $DOCKER pull -q "$image" >/dev/null 2>"$work/pull" || cannot_download
    # At night: exactly the image whose signature was checked.
    [ -z "${KINOLUNE_IMAGE_DIGEST:-}" ] || $DOCKER image inspect -f '{{join .RepoDigests " "}}' "$image" | grep -qF "$KINOLUNE_IMAGE_DIGEST" ||
        die "the image is not the one that was signed: not installing" "образ не тот, что был подписан: не устанавливаю" "образ не той, що був підписаний: не встановлюю"
    # A release from before the web page: the newest build has it.
    if [ -z "$version" ] && [ "$($DOCKER image inspect -f '{{index .Config.Labels "app.kinolune.web-setup"}}' "$image" 2>/dev/null)" != 1 ]; then
        image=$IMAGE_REPO:edge
        $DOCKER pull -q "$image" >/dev/null 2>"$work/pull" || cannot_download
        v=$($DOCKER image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$image" 2>/dev/null) || v=
        say "  The last release has no web page yet, so this is the newest test build: ${v:-edge}." \
            "  В последнем выпуске ещё нет веб-страницы, поэтому ставится самая новая тестовая сборка: ${v:-edge}." \
            "  В останньому випуску ще немає веб-сторінки, тому ставиться найновіша тестова збірка: ${v:-edge}."
    fi
}

# Runs $2 on the data volume with the programs of image $1; the rest are its
# arguments, after the folder.
in_data() {
    img=$1
    run=$2
    shift 2
    # As the server itself: root without a right could not read its data.
    set -- --entrypoint /bin/sh "$img" -c "$run" sh /data "$@"
    # A folder of a person instead of a volume: SELinux would hide it.
    case ${data_mount:-} in /*) set -- --security-opt label=disable "$@" ;; esac
    $DOCKER run --rm --network none --user "${data_user:-$IMAGE_USER}:${data_user:-$IMAGE_USER}" --cap-drop ALL --security-opt no-new-privileges -v "${data_mount:-$NAME-data}:/data" "$@"
}

# The copy of the data lies in the volume itself: .before-update, complete or
# not there. Beside it .update says how far an update got: «copied <when the
# old server was started last>» or «restoring».
# $2: that time; $3: empty when an earlier update was undone in this run.
# shellcheck disable=SC2016 # these expand in the container
KEEP_DATA='set -eu
[ -z "$3" ] || sh -c "$4" sh "$1"
cd "$1"
rm -rf .update .before-update .before-update.new .before-update.done
need=1024
for f in *; do [ ! -f "$f" ] || need=$((need + $(wc -c < "$f") / 1024 + 4)); done
free=$(df -Pk . | { read -r _; read -r _ _ _ free _; echo "$free"; })
[ "$free" -gt "$need" ] || exit 28
mkdir -m 0700 .before-update.new
for f in *; do if [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ]; then cp -p "$f" .before-update.new/; fi; done
sync
mv .before-update.new .before-update
echo "copied $2" > .update'
# Every step can be cut short and done again.
# shellcheck disable=SC2016
BRING_BACK='set -eu
cd "$1"
echo restoring > .update.new
mv -f .update.new .update
[ -d .before-update ] || exit 0
sh -c "$3" sh "$1" "$2"
for f in .before-update/*; do
    [ ! -f "$f" ] || ln "$f" "${f##*/}" 2>/dev/null || cp -p "$f" "${f##*/}"
done
sync
mv .before-update .before-update.done'
# shellcheck disable=SC2016
DROP_KEPT='cd "$1" && rm -rf .before-update .before-update.new .before-update.done .update'
# shellcheck disable=SC2016
SAVE_KEPT='cd "$1" && mv .before-update "$2" && rm -f .update'

# For wait_health: false when the server only falls over again and again.
docker_alive() {
    case $($DOCKER container inspect -f '{{.State.Status}} {{.RestartCount}}' "$NAME" 2>/dev/null) in
    running\ [012] | restarting\ [012] | created\ 0) return 0 ;;
    *) return 1 ;;
    esac
}

# Goes back from container $new_id (or nothing) to $old_id. Containers are
# named by their ids: a name may mean another one by now. $data_back: the new
# server has worked on the data, so the copy comes back too.
docker_back() {
    if [ -n "$new_id" ]; then
        $DOCKER update --restart no "$new_id" >/dev/null 2>&1 || true
        $DOCKER stop "$new_id" >/dev/null 2>&1 || true
    fi
    if [ -n "$data_back" ] && ! in_data "$old_image" "$BRING_BACK" "$(failed_name)" "$SET_ASIDE"; then
        say "The data could not be put back: is the disk full? The copy is safe in the volume $NAME-data (.before-update). Free some space and run this command again." \
            "Не удалось вернуть данные: диск заполнен? Копия цела, она в томе $NAME-data (.before-update). Освободите место и повторите команду." \
            "Не вдалося повернути дані: диск заповнено? Копія ціла, вона в томі $NAME-data (.before-update). Звільніть місце й повторіть команду." >&2
        return 1
    fi
    [ -z "$new_id" ] || $DOCKER rm -f "$new_id" >/dev/null 2>&1 || true
    [ "$(of .Name "$old_id")" = "/$NAME" ] || $DOCKER rename "$old_id" "$NAME" || true
    # «always» until it runs: it would come up after a power cut now, too.
    $DOCKER update --restart always "$old_id" >/dev/null 2>&1 || true
    in_data "$old_image" "$DROP_KEPT" || true
    $DOCKER start "$old_id" >/dev/null || true
    $DOCKER update --restart unless-stopped "$old_id" >/dev/null 2>&1 || true
    port=$(label "$old_id" app.kinolune.port)
    old_is_back docker_alive
}

started() { of .State.StartedAt "$1"; }
never_started() { case $(started "$1") in '' | 0001-*) return 0 ;; *) return 1 ;; esac; }

docker_undo() {
    close_new
    # Made by this run, or nothing.
    new_id=
    [ ! -s "$work/new" ] || new_id=$(cat "$work/new" 2>/dev/null || as_root cat "$work/new") # sudo may have a strict umask
    if [ -z "$old_id" ]; then
        [ -z "$new_id" ] || $DOCKER rm -f "$new_id" >/dev/null 2>&1 || true
        # shellcheck disable=SC2086 # volumes made a moment ago, or nothing
        [ -z "$new_volumes" ] || $DOCKER volume rm $new_volumes >/dev/null 2>&1 || true
        say "What this run added is removed again." "То, что добавил этот запуск, убрано." "Те, що додав цей запуск, прибрано." >&2
        return 0
    fi
    data_back=1
    [ -n "$new_id" ] && ! never_started "$new_id" || data_back=
    docker_back || true
}

# ------------------------------------------------------- Docker Compose

# A server that stands in somebody's own compose file (SRV-035): only the
# number of the version in that file changes. The data and the file are copied
# first, and both come back when the new version does not start.

# docker compose for the project of the server, as it was started.
compose() {
    n=$#
    for a in -p "$project_name" --project-directory "$project"; do set -- "$@" "$a"; done
    old_ifs=$IFS
    IFS=,
    for f in $project_files; do set -- "$@" -f "$f"; done
    IFS=$old_ifs
    # What was asked goes behind the options.
    while [ "$n" -gt 0 ]; do
        set -- "$@" "$1"
        shift
        n=$((n - 1))
    done
    # A compose file may use $HOME: see compose_home.
    # shellcheck disable=SC2086 # «sudo docker» is two words
    HOME=${project_home:-$HOME} $DOCKER compose "$@"
}

# What the service would be now is what the server was started with.
compose_unchanged() {
    now=$(compose config --hash "$project_service" 2>/dev/null | sed 's/.* //') || now=
    [ -n "$now" ] && [ "$now" = "$(label "$NAME" com.docker.compose.config-hash)" ]
}

# Whose $HOME the file was started with: ours, or that of its owner when
# somebody else (root, at night) runs this.
compose_home() {
    project_home=
    ! compose_unchanged || return 0
    project_home=$(getent passwd "$(stat -c %u "${project_files%%,*}" 2>/dev/null)" 2>/dev/null | cut -d : -f 6) || project_home=
    compose_unchanged
}

# The file with the line «image: $1»; nothing unless there is exactly one.
compose_file_of() {
    found=
    old_ifs=$IFS
    IFS=,
    for f in $project_files; do
        IFS=$old_ifs
        n=$(grep -cE "^[[:space:]]*image:[[:space:]]*[\"']?$(printf '%s' "$1" | sed 's/[.[\*^$/]/\\&/g')[\"']?[[:space:]]*(#.*)?\$" "$f") || n=0
        case $n in
        0) ;;
        1) [ -z "$found" ] || { found=; break; }; found=$f ;;
        *) found=; break ;;
        esac
        IFS=,
    done
    IFS=$old_ifs
    printf '%s' "$found"
}

# Where the server listens, seen from this computer.
compose_listens() {
    listen=$($DOCKER container inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" | sed -n 's/^ALPHA_MEDIA_LISTEN=//p')
    port=${listen##*:}
    case $port in '' | *[!0-9]*) port=$PORT ;; esac
    host=${listen%:*}
    if [ "$(of .HostConfig.NetworkMode "$NAME")" = host ]; then
        case $host in '' | "$listen" | 0.0.0.0 | '[::]') ;; *) at=$host ;; esac
        return 0
    fi
    out=$($DOCKER container port "$NAME" "$port/tcp" 2>/dev/null | head -n 1)
    [ -n "$out" ] || die "port $port of the container $NAME is not published, so this script cannot see whether the server works. Nothing was changed" \
        "порт $port контейнера $NAME не опубликован, и этот скрипт не увидит, работает ли сервер. Ничего не изменено" \
        "порт $port контейнера $NAME не опубліковано, і цей скрипт не побачить, чи працює сервер. Нічого не змінено"
    port=${out##*:}
    case ${out%:*} in 0.0.0.0 | '[::]' | '') ;; *) at=${out%:*} ;; esac
}

# The volume or the folder with the data of the server, and whose they are.
data_place() { $DOCKER container inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/kinolune-server"}}{{if .Name}}{{.Name}}{{else}}{{.Source}}{{end}}{{end}}{{end}}' "$NAME"; }
data_owner() {
    u=$(of .Config.User "$NAME")
    u=${u%%:*}
    case $u in '' | 0 | root) u=$IMAGE_USER ;; esac
    echo "$u"
}

compose_by_hand() {
    die "$1. Update it yourself: cd $project && docker compose pull && docker compose up -d. Nothing was changed" \
        "$2. Обновите сами: cd $project && docker compose pull && docker compose up -d. Ничего не изменено" \
        "$3. Оновіть самі: cd $project && docker compose pull && docker compose up -d. Нічого не змінено"
}

# A compose file from before alpha.5 (BUG-752) takes every right away and gives
# none back. Since then the image starts as root, to start the keeper that
# deletes films and to become the server's own user: there it cannot, and
# restarts for ever. Such a file gets the user it had before.
compose_needs_user() {
    case $(of .HostConfig.CapDrop "$NAME") in *ALL*) ;; *) return 1 ;; esac
    case $(of .HostConfig.CapAdd "$NAME") in *SETUID*) return 1 ;; esac
    ! compose config "$project_service" 2>/dev/null | grep -q '^    user:'
}

# Puts the file and, if the new server has worked on them, the data back.
compose_undo() {
    [ ! -f "$compose_file$COMPOSE_KEPT" ] || { cat "$compose_file$COMPOSE_KEPT" > "$compose_file" && rm -f "$compose_file$COMPOSE_KEPT"; }
    if [ -n "$data_back" ]; then
        compose stop "$project_service" >/dev/null 2>&1 || true
        in_data "$old_image" "$BRING_BACK" "$(failed_name)" "$SET_ASIDE" || {
            say "The data could not be put back: is the disk full? The copy is safe beside them (.before-update). Free some space and run this command again." \
                "Не удалось вернуть данные: диск заполнен? Копия цела, она лежит рядом с ними (.before-update). Освободите место и повторите команду." \
                "Не вдалося повернути дані: диск заповнено? Копія ціла, вона лежить поруч із ними (.before-update). Звільніть місце й повторіть команду." >&2
            return 1
        }
    fi
    # The name may mean the new image by now (latest): the old server starts
    # from the image it had.
    [ -z "$moving" ] || $DOCKER image tag "$old_image" "$old_ref" >/dev/null 2>&1 || true
    in_data "$old_image" "$DROP_KEPT" || true
    compose up -d --no-deps --pull never "$project_service" >/dev/null 2>&1 || true
    old_is_back docker_alive
}

# The copy of the compose file while an update runs.
COMPOSE_KEPT=.before-kinolune-update

compose_update() {
    project_name=$(label "$NAME" com.docker.compose.project)
    project_service=$(label "$NAME" com.docker.compose.service)
    project_files=$(label "$NAME" com.docker.compose.project.config_files)
    $DOCKER compose version >/dev/null 2>&1 || compose_by_hand "there is no docker compose here" "здесь нет docker compose" "тут немає docker compose"
    old_ifs=$IFS
    IFS=,
    for f in $project_files; do
        [ -f "$f" ] || { IFS=$old_ifs; compose_by_hand "the compose file of the server is not there any more ($f)" "файла compose, из которого запущен сервер, больше нет ($f)" "файлу compose, з якого запущено сервер, більше немає ($f)"; }
    done
    IFS=$old_ifs
    old_image=$(of .Image "$NAME")
    old_ref=$(of .Config.Image "$NAME")
    compose_listens
    data_mount=$(data_place)
    [ -n "$data_mount" ] || compose_by_hand "the data of the server are not in a volume or a folder (/var/lib/kinolune-server)" \
        "данные сервера не вынесены в том или папку (/var/lib/kinolune-server)" \
        "дані сервера не винесено в том або теку (/var/lib/kinolune-server)"
    data_user=$(data_owner)

    # Cut short last time: a server that works goes on, else the old one.
    data_back=1
    moving=
    compose_file=
    old_ifs=$IFS
    IFS=,
    for f in $project_files; do [ ! -f "$f$COMPOSE_KEPT" ] || compose_file=$f; done
    IFS=$old_ifs
    # shellcheck disable=SC2016 # expands in the container
    state=$(in_data "$old_image" 'cat "$1/.update" 2>/dev/null' || true)
    if [ -n "$state$compose_file" ]; then
        step "The last update was interrupted: looking whether the server works" "Прошлое обновление прервалось: проверяю, работает ли сервер" "Минуле оновлення перервалося: перевіряю, чи працює сервер"
        if [ "$state" != restoring ] && wait_health docker_alive 120; then
            in_data "$old_image" "$DROP_KEPT" || true
            [ -z "$compose_file" ] || rm -f "$compose_file$COMPOSE_KEPT"
        else
            [ -n "$compose_file" ] || compose_file=${project_files%%,*}
            [ -n "$state" ] || data_back=
            compose_undo || exit 1
            old_image=$(of .Image "$NAME")
            old_ref=$(of .Config.Image "$NAME")
        fi
    fi

    step "Downloading the server" "Скачиваю сервер" "Завантажую сервер"
    docker_image
    new_image=$($DOCKER image inspect -f '{{.Id}}' "$image")
    if [ "$new_image" = "$old_image" ]; then
        say "Kinolune server is up to date." "Сервер Kinolune уже последней версии." "Сервер Kinolune вже останньої версії."
        return 0
    fi
    # What the file says now and will say: a name that always means the last
    # version stays.
    old_tag=${old_ref##*:}
    new_ref=$old_ref
    case $old_tag in
    latest | edge) moving=1 ;;
    *)
        number=$($DOCKER image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$image" 2>/dev/null) || number=
        [ -n "$number" ] || compose_by_hand "the new image does not say its version" "новый образ не называет свою версию" "новий образ не називає свою версію"
        new_ref=${KINOLUNE_IMAGE:-${old_ref%:*}:$number}
        compose_file=$(compose_file_of "$old_ref")
        [ -n "$compose_file" ] || compose_by_hand "there is no single line «image: $old_ref» in the compose file" \
            "в файле compose нет одной строки «image: $old_ref»" \
            "у файлі compose немає одного рядка «image: $old_ref»"
        [ -w "$compose_file" ] || compose_by_hand "the compose file cannot be written ($compose_file)" "в файл compose нельзя писать ($compose_file)" "у файл compose не можна писати ($compose_file)" ;;
    esac
    # Whoever changed the file, or its settings in .env, has not applied that
    # yet: an update must not do it for them.
    compose_home || compose_by_hand "the compose file or its settings are not those the server was started with" \
        "файл compose или его настройки уже не те, с которыми запущен сервер" \
        "файл compose або його налаштування вже не ті, з якими запущено сервер"

    still_free
    step "Updating" "Обновляю" "Оновлюю"
    data_back=
    undo=compose_undo
    user_line=
    if compose_needs_user; then
        [ -n "$compose_file" ] || compose_file=$(compose_file_of "$old_ref")
        # Without the line the new version will not start, and the old one
        # comes back.
        [ -z "$compose_file" ] || [ ! -w "$compose_file" ] || user_line=1
    fi
    edit=1
    [ -z "$moving" ] || [ -n "$user_line" ] || edit=
    [ -z "$edit" ] || cp -p "$compose_file" "$compose_file$COMPOSE_KEPT"
    compose stop "$project_service" >/dev/null 2>&1
    in_data "$old_image" "$KEEP_DATA" "$(started "$NAME")" prune "$PRUNE_FAILED" || no_copy $?
    if [ -n "$moving" ]; then
        $DOCKER image tag "$image" "$old_ref"
    else
        $DOCKER image inspect "$new_ref" >/dev/null 2>&1 || $DOCKER image tag "$image" "$new_ref"
    fi
    if [ -n "$edit" ]; then
        sed "/^[[:space:]]*image:/s|$(printf '%s' "$old_ref" | sed 's/[.[\*^$|]/\\&/g')|$new_ref|" "$compose_file$COMPOSE_KEPT" > "$work/compose"
        [ -z "$user_line" ] || {
            sed "s|^\\([[:space:]]*\\)image:[[:space:]]*[\"']\\{0,1\\}$(printf '%s' "$new_ref" | sed 's/[.[\*^$|]/\\&/g')[\"']\\{0,1\\}\\([[:space:]].*\\)\\{0,1\\}\$|&\\
\\1user: \"$IMAGE_USER:$IMAGE_USER\"|" "$work/compose" > "$work/compose.user" && mv "$work/compose.user" "$work/compose"
        }
        # The same file, with its owner and rights.
        cat "$work/compose" > "$compose_file"
    fi
    data_back=1
    if ! compose up -d --no-deps --pull never "$project_service" >"$work/up" 2>&1 || ! wait_health docker_alive; then
        cat "$work/up" >&2
        $DOCKER logs --tail 30 "$NAME" >&2 || true
        did_not_start
        die "the new version did not start: see the log above" "новая версия не запустилась: журнал выше" "нова версія не запустилася: журнал вище"
    fi
    undo=
    in_data "$new_image" "$DROP_KEPT" || true
    [ -z "$edit" ] || rm -f "$compose_file$COMPOSE_KEPT"
    echo
    say "Kinolune server is updated and running: $new_ref" "Сервер Kinolune обновлён и работает: $new_ref" "Сервер Kinolune оновлено, він працює: $new_ref"
    [ -n "$moving" ] || say "  The number of the version in $compose_file is changed too." "  Номер версии в $compose_file тоже изменён." "  Номер версії в $compose_file теж змінено."
    [ -z "$user_line" ] || say "  The line user: \"$IMAGE_USER:$IMAGE_USER\" is added there: the file gives the server no rights to change its user by itself." \
        "  Туда добавлена строка user: \"$IMAGE_USER:$IMAGE_USER\": файл не даёт серверу прав сменить пользователя самому." \
        "  Туди додано рядок user: \"$IMAGE_USER:$IMAGE_USER\": файл не дає серверу прав змінити користувача самому."
}

foreign_previous() {
    die "a container named $NAME-previous exists and is not ours: rename or remove it first. Nothing was changed" \
        "контейнер с именем $NAME-previous уже есть, и он не наш: сначала переименуйте или удалите его. Ничего не изменено" \
        "контейнер з іменем $NAME-previous вже є, і він не наш: спершу перейменуйте або видаліть його. Нічого не змінено"
}

# The last update was cut short (power, a closed window). Whichever server has
# worked on the data since then goes on with them; the copy comes back only
# when the new one never worked.
docker_recover() {
    exists "$NAME-previous" || return 0
    ours "$NAME-previous" || foreign_previous
    old_id=$(of .Id "$NAME-previous")
    old_image=$(of .Image "$old_id")
    new_id=
    if exists "$NAME"; then
        ours "$NAME" || die "a container named $NAME exists and is not ours: rename or remove it first" \
            "контейнер с именем $NAME уже есть, и он не наш: сначала переименуйте или удалите его" \
            "контейнер з іменем $NAME вже є, і він не наш: спершу перейменуйте або видаліть його"
        new_id=$(of .Id "$NAME")
    fi
    # shellcheck disable=SC2016 # expands in the container
    state=$(in_data "$old_image" 'cat "$1/.update" 2>/dev/null' || true)
    data_back=
    if [ "$state" = restoring ]; then
        data_back=1
    elif [ "$(of .State.Running "$old_id")" != true ] && [ -n "$new_id" ] && ! never_started "$new_id"; then
        step "The last update was interrupted: looking whether the new server works" "Прошлое обновление прервалось: проверяю, работает ли новый сервер" "Минуле оновлення перервалося: перевіряю, чи працює новий сервер"
        port=$(label "$new_id" app.kinolune.port)
        [ "$(of .State.Running "$new_id")" = true ] || $DOCKER start "$new_id" >/dev/null 2>&1 || true
        if wait_health docker_alive; then
            docker_accept
            return 0
        fi
        if $DOCKER logs "$new_id" 2>&1 | grep -q listening; then
            # It worked before it broke, and people may have used it.
            saved=.saved-before-update-$(date +%Y%m%d-%H%M%S)
            in_data "$old_image" "$SAVE_KEPT" "$saved" || true
            say "The new server worked and stopped working: its data stay. The copy from before the update is in the volume $NAME-data, $saved." \
                "Новый сервер работал и перестал: его данные остаются. Копия, сделанная до обновления, лежит в томе $NAME-data, $saved." \
                "Новий сервер працював і перестав: його дані лишаються. Копія, зроблена до оновлення, лежить у томі $NAME-data, $saved."
            $DOCKER rm "$old_id" >/dev/null 2>&1 || true
            return 0
        fi
        # The old one was started by hand in between: the data are its own.
        [ "$state" = "copied $(started "$old_id")" ] && data_back=1
        [ -n "$state" ] || data_back=1
    fi
    recovered=1
    step "The last update was interrupted: bringing the server back first" "Прошлое обновление прервалось: сначала возвращаю сервер" "Минуле оновлення перервалося: спершу повертаю сервер"
    docker_back || exit 1
}

# The new server works: the old one and the copy have done their work.
docker_accept() {
    $DOCKER rm -f "$old_id" >/dev/null 2>&1 || true
    in_data "$(of .Image "$NAME")" "$DROP_KEPT" || true
}

docker_main() {
    # Before SRV-027 the port stood in the home folder of whoever installed.
    FIREWALL_MARK=/etc/$NAME.firewall
    FIREWALL_MARK_OLD=${XDG_CONFIG_HOME:-$HOME/.config}/$NAME/firewall-port
    work=$(mktemp -d)
    keep_proxy
    old_id=
    new_id=
    recovered=
    if [ "$action" = uninstall ]; then
        if ! command -v docker >/dev/null 2>&1; then
            say "Kinolune server is not installed." "Сервер Kinolune не установлен." "Сервер Kinolune не встановлено."
            return 0
        fi
        lock
        docker_ready
        docker_uninstall
        return 0
    fi
    computer_fits
    command -v curl >/dev/null 2>&1 || need_curl
    lock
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
    if [ -z "$docker_from" ] && docker_in_vm; then in_vm=1; fi
    if [ -z "$docker_from" ] && exists "$NAME"; then
        project=$(label "$NAME" com.docker.compose.project.working_dir)
        if [ -n "$project" ]; then
            compose_update
            return 0
        fi
        ours "$NAME" || die "a container named $NAME exists and is not ours: rename or remove it first" \
            "контейнер с именем $NAME уже есть, и он не наш: сначала переименуйте или удалите его" \
            "контейнер з іменем $NAME вже є, і він не наш: спершу перейменуйте або видаліть його"
        old=1
        was_whole=$(label "$NAME" app.kinolune.whole)
        ask_whole "$was_whole"
        if [ -z "$media" ]; then
            if [ "$whole" = 1 ]; then
                # Only the folders beside the whole computer are remembered.
                media=$(label "$NAME" app.kinolune.extra | tr ':' '\n')
            else
                media=$(label "$NAME" app.kinolune.media | tr ':' '\n')
            fi
            media_missing
        fi
        old_port=$(label "$NAME" app.kinolune.port)
        if [ -z "$port_wanted" ] || [ "$port_wanted" = "$old_port" ]; then port=$old_port; else pick_port; fi
    else
        pick_port
        whole=${whole:-1}
    fi
    TMPFILES=/etc/tmpfiles.d/$NAME.conf
    pass_user=$IMAGE_USER
    # Folders that the person named before stay meant (say_closed).
    named_before=
    if [ -n "$old" ]; then
        passes=$(label "$NAME" app.kinolune.passes | tr ':' '\n')
        [ -z "$passes" ] || passes="$passes
"
        acls=$(label "$NAME" app.kinolune.acls)
        [ -z "$acls" ] || acls="$acls
"
        [ "$was_whole" != 0 ] || named_before=$(label "$NAME" app.kinolune.media | tr ':' '\n')
    fi
    namesake=$(getent passwd "$IMAGE_USER" 2>/dev/null | cut -d : -f 1) || namesake=
    # The folders named by the person beside the whole computer: they may be
    # where it does not look (/var/films).
    extra=
    if [ "$whole" = 1 ]; then
        extra=$media
        media=$(whole_folders)
        extra=$(printf '%s\n' "$extra" | while IFS= read -r d; do
            [ -z "$d" ] || d=$(shown_at "$d")
            [ -z "$d" ] || printf '%s\n' "$media" | grep -qxF -- "$d" || printf '%s\n' "$d"
        done)
        media="$media
$extra"
    fi
    case $port in '' | *[!0-9]*) port=$PORT ;; esac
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
        if [ "$whole" = 1 ]; then
            say_whole
        else
            say "  - it can read, but not change, these folders:" "  - он может читать, но не менять эти папки:" "  - він може читати, але не змінювати ці теки:"
            printf '%s\n' "$media" | sed -e '/^$/d' -e 's/^/      /'
        fi
        if [ -n "$in_vm" ]; then
            say "  - Docker Desktop hides from the server who connects: do not forward port $port on your router" \
                "  - Docker Desktop скрывает от сервера, кто подключается: не пробрасывайте порт $port на роутере" \
                "  - Docker Desktop приховує від сервера, хто під’єднується: не прокидайте порт $port на роутері"
        else
            say "  - only your home network can connect" "  - подключиться можно только из домашней сети" "  - під’єднатися можна лише з домашньої мережі"
        fi
        say "  Remove later: the same command with  --uninstall  at the end" "  Удалить потом: та же команда с  --uninstall  в конце" "  Видалити потім: та сама команда з  --uninstall  у кінці"
        confirm "Continue?" "Продолжить?" "Продовжити?" || exit 1
    fi
    [ -z "$docker_from" ] || docker_install
    step "Downloading the server" "Скачиваю сервер" "Завантажую сервер"
    docker_image
    [ -z "$docker_from" ] || docker_works

    # The container: no root, no capabilities, nothing writable but its data,
    # a read-only view of the media.
    # The four rights are for the first moment (the program becomes the server's
    # own user) and for its keeper, which deletes and adds films for you, yours
    # and not root's (CHOWN), and nothing else; the server itself has none (SRV-030).
    set -- --restart unless-stopped --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add DAC_OVERRIDE --cap-add CHOWN \
        --security-opt no-new-privileges \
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
    if [ -n "$in_vm" ]; then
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
        # A disc in the drive plays on the devices of the family (PLAY-020).
        for drive in /dev/sr[0-9]*; do
            [ -b "$drive" ] || continue
            harmless_group "$(group_of "$drive")" || continue
            set -- "$@" --device "$drive:$drive:r" --group-add "$(group_of "$drive")"
        done
    fi
    # The server can give up the right to change files (Landlock), so that a
    # disk plugged in later is not writable for it either. Where it cannot,
    # such a disk is not shown to it before the next start.
    can_lock=
    if $DOCKER run --rm --network none --cap-drop ALL --security-opt no-new-privileges --read-only --entrypoint /usr/local/bin/alpha-media "$image" can-lock >/dev/null 2>&1; then
        can_lock=1
        set -- "$@" -e ALPHA_MEDIA_READ_ONLY=on
    fi
    # The folders named with --media: the server joins their groups and yours,
    # and sees nothing else of the computer. With the whole computer it joins
    # none: a group opens what others may not read everywhere, your private
    # files and the sockets of your programs too.
    # The label keeps the whole list: a disk that is not plugged in today is
    # there again at the next update.
    # A folder named beside the whole computer may be in what is mounted.
    in_another() {
        for t in $media; do
            [ "$t" = "$1" ] || case $1 in "$t"/*) return 0 ;; esac
        done
        return 1
    }
    roots=
    wanted=
    groups=" "
    g=
    [ "$whole" = 1 ] || g=$(person_group) || g=
    ! harmless_group "$g" || { groups="$groups$g "; set -- "$@" --group-add "$g"; }
    old_ifs=$IFS
    IFS='
'
    for d in $media; do
        [ -n "$d" ] || continue
        wanted="$wanted${wanted:+:}$d"
        [ -d "$d" ] || [ "$d" = /run/media ] || continue
        # Disks plugged in later show up too, where the system shares its mounts.
        later=
        up=$d
        [ -d "$up" ] || up=/run
        [ -z "$slave" ] || [ -z "$can_lock" ] || case $(findmnt -n -o PROPAGATION -T "$up" 2>/dev/null) in
        *shared* | *slave*) later=1 ;;
        esac
        if [ "$whole" = 1 ]; then
            # A folder may be gone after a restart of the computer (/run/media
            # is in memory, another was deleted). With --mount the container
            # would not start, with -v Docker makes an empty one.
            in_another "$d" || set -- "$@" -v "$d:$d${later:+:rslave}"
        else
            set -- "$@" --mount "type=bind,src=$d,dst=$d${later:+,bind-propagation=rslave}"
        fi
        roots="$roots${roots:+:}$d"
        [ "$whole" != 1 ] && [ -d "$d" ] || continue
        g=$(group_of "$d")
        case $groups in
        *" $g "*) ;;
        *) ! harmless_group "$g" || { groups="$groups$g "; set -- "$@" --group-add "$g"; } ;;
        esac
    done
    IFS=$old_ifs
    set -- "$@" -e "ALPHA_MEDIA_ROOTS=$roots" --label "app.kinolune.media=$wanted" --label "app.kinolune.whole=$whole"
    if [ "$whole" = 1 ]; then
        set -- "$@" -e ALPHA_MEDIA_WHOLE_COMPUTER=on -e "ALPHA_MEDIA_HOME=$(shown_at "$(person_home)")" \
            --label "app.kinolune.extra=$(printf '%s\n' "$extra" | sed '/^$/d' | tr '\n' ':' | sed 's/:$//')"
    fi

    old_image=
    new_volumes=
    old_id=
    undo=close_new
    if [ "$(uname -s)" != Linux ] || [ -n "$in_vm" ]; then
        pass_by=off
    elif [ "$whole" = 1 ]; then
        open_folders "$extra"
    else
        command -v sudo >/dev/null 2>&1 || pass_by=root
        [ -z "$namesake" ] || pass_by=off
    fi
    set -- "$@" -e "ALPHA_MEDIA_PASS=$pass_by" -e "ALPHA_MEDIA_INSTALL_COMMAND=curl -fsSL $SELF_URL | sh -s -- --docker" \
        --label "app.kinolune.acls=$(printf '%s' "$acls")" \
        --label "app.kinolune.passes=$(printf '%s\n' "$passes" | sed '/^$/d' | tr '\n' ':' | sed 's/:$//')"
    if [ -n "$old" ]; then
        still_free
        step "Updating" "Обновляю" "Оновлюю"
        old_id=$(of .Id "$NAME")
        old_image=$(of .Image "$NAME")
        undo=docker_undo
        # If the power goes out from here on, the old server starts again
        # with the computer (a stopped container would not).
        $DOCKER update --restart always "$NAME" >/dev/null
        $DOCKER stop "$NAME" >/dev/null
        in_data "$old_image" "$KEEP_DATA" "$(started "$old_id")" "${recovered:-prune}" "$PRUNE_FAILED" || no_copy $?
        $DOCKER rename "$NAME" "$NAME-previous"
    else
        step "Starting" "Запускаю" "Запускаю"
        undo=docker_undo
        for v in "$NAME-data" "$NAME-keys"; do
            $DOCKER volume inspect "$v" >/dev/null 2>&1 && continue
            $DOCKER volume create "$v" >/dev/null
            new_volumes="$new_volumes $v"
        done
    fi
    # The undo removes the container that is named in this file, no other.
    $DOCKER create --cidfile "$work/new" --name "$NAME" "$@" "$image" >/dev/null
    [ -z "$old" ] || $DOCKER update --restart no "$old_id" >/dev/null
    if ! $DOCKER start "$NAME" >/dev/null || ! wait_health docker_alive; then
        $DOCKER logs --tail 30 "$NAME" >&2 || true
        [ -z "$old" ] || did_not_start
        [ -z "$old" ] || die "the new version did not start: see the log above" "новая версия не запустилась: журнал выше" "нова версія не запустилася: журнал вище"
        die "the server did not start: see the log above" "сервер не запустился: журнал выше" "сервер не запустився: журнал вище"
    fi
    undo=
    if [ -n "$old" ]; then
        docker_accept
        # The old version of the server would only take space now.
        [ "$old_image" = "$($DOCKER container inspect -f '{{.Image}}' "$NAME")" ] || $DOCKER image rm "$old_image" >/dev/null 2>&1 || true
        # Back to a few folders: they are mounted themselves, without a pass.
        if [ "$whole" = 0 ]; then
            take_passes "$passes"
            close_disks
        fi
    fi
    if [ -n "$old" ]; then
        [ "$port" = "$old_port" ] || firewall_move
    elif [ "$(uname -s)" = Linux ] && [ -n "$firewall" ]; then
        if [ -n "$(firewall_kind)" ]; then
            if [ "$(id -u)" -eq 0 ] || { has_tty && confirm "A firewall is on. Let your home network reach the server (sudo)?" "Включён брандмауэр. Открыть сервер для домашней сети (нужен sudo)?" "Увімкнено брандмауер. Відкрити сервер для домашньої мережі (потрібен sudo)?"; }; then
                firewall_open
            else
                firewall_hint
            fi
        fi
    fi
    echo
    if [ -n "$old" ]; then say "Kinolune server is updated and running." "Сервер Kinolune обновлён и работает." "Сервер Kinolune оновлено, він працює."
    else say "Kinolune server is installed and running." "Сервер Kinolune установлен и работает." "Сервер Kinolune встановлено, він працює."; fi
    code=$($DOCKER exec "$NAME" cat /var/lib/kinolune-server/setup-code.txt 2>/dev/null | tr -d '[:space:]') || code=
    finish "$DOCKER exec $NAME alpha-media" "$code" "$DOCKER exec $NAME cat /var/lib/kinolune-server/setup-code.txt"
    if [ "$whole" = 1 ]; then meant="$(shown_at "$(person_home)")
$extra
$named_before"; else meant=$media; fi
    # shellcheck disable=SC2086 # «sudo docker» is two words
    # Asked as the server: root in the container could read everything.
    say_closed "$meant" alpha-media $DOCKER exec -u "$IMAGE_USER" "$NAME"
    if [ -n "$slave" ] && [ -z "$can_lock" ]; then
        say "A disk that you plug in later is seen after a restart of the server: $DOCKER restart $NAME" \
            "Диск, который вы подключите позже, сервер увидит после перезапуска: $DOCKER restart $NAME" \
            "Диск, який ви під’єднаєте пізніше, сервер побачить після перезапуску: $DOCKER restart $NAME"
    fi
    if [ -n "$docker_from" ] && [ "$(id -u)" -ne 0 ]; then
        say "Docker works through sudo. Without sudo: sudo usermod -aG docker \$USER, then sign in again. It gives your user the full rights of root." \
            "Docker работает через sudo. Без sudo: sudo usermod -aG docker \$USER и войдите в систему заново. Это даёт вашему пользователю все права root." \
            "Docker працює через sudo. Без sudo: sudo usermod -aG docker \$USER і увійдіть у систему знову. Це дає вашому користувачу всі права root."
    fi
}

# An update without --media, and a folder from before is not here: a disk that
# is not plugged in, most of the time.
media_missing() {
    gone=$(printf '%s\n' "$media" | while read -r d; do [ -z "$d" ] || [ -d "$d" ] || [ "$d" = /run/media ] || printf '      %s\n' "$d"; done)
    [ -n "$gone" ] || return 0
    say "These folders of the server are not on this computer now:" "Этих папок сервера сейчас нет на компьютере:" "Цих тек сервера зараз немає на комп’ютері:"
    printf '%s\n' "$gone"
    say "Is a disk not plugged in? Plug it in and run this command again. Without it the server will not see these films until the next update. To forget the folder, name the ones you need: --media /path" \
        "Не подключён диск? Подключите его и повторите команду. Без него сервер не увидит эти фильмы до следующего обновления. Чтобы забыть папку, перечислите нужные: --media /путь" \
        "Не під’єднано диск? Під’єднайте його й повторіть команду. Без нього сервер не побачить ці фільми до наступного оновлення. Щоб забути теку, перелічіть потрібні: --media /шлях"
    [ -z "$yes" ] || return 0
    has_tty || die "nothing was changed. Add --yes to update without them" "ничего не изменено. Чтобы обновить без них, добавьте --yes" "нічого не змінено. Щоб оновити без них, додайте --yes"
    printf '%s [y/N] ' "$(say "Update without them?" "Обновить без них?" "Оновити без них?")"
    read -r answer < /dev/tty || answer=n
    case $answer in [YyДдТт]*) ;; *) exit 1 ;; esac
}

docker_uninstall() {
    if ! exists "$NAME" && ! ours "$NAME-previous" && [ -z "$purge" ]; then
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
    ! exists "$NAME" || ours "$NAME" || die "the container $NAME is not ours: not touching it" "контейнер $NAME не наш: не трогаю" "контейнер $NAME не наш: не чіпаю"
    if [ -n "$purge" ]; then
        # Data that another container uses would stay behind.
        others=$(for v in "$NAME-data" "$NAME-keys"; do $DOCKER ps -a --filter "volume=$v" --format '{{.Names}}'; done | sort -u | grep -vx -e "$NAME" -e "$NAME-previous" | tr '\n' ' ') || others=
        ! exists "$NAME-previous" || ours "$NAME-previous" || others="$others$NAME-previous "
        [ -z "$others" ] || die "other containers use the server's data: $others- remove them first. Nothing was changed" \
            "данные сервера использует другой контейнер: $others- сначала удалите его. Ничего не изменено" \
            "дані сервера використовує інший контейнер: $others- спершу видаліть його. Нічого не змінено"
    elif ours "$NAME-previous"; then
        # An update was interrupted: the data that stay must be whole.
        docker_recover
    fi
    step "Removing the Kinolune server" "Удаляю сервер Kinolune" "Видаляю сервер Kinolune"
    mode=docker
    nightly_off
    pass_user=$IMAGE_USER
    TMPFILES=/etc/tmpfiles.d/$NAME.conf
    passes=$(label "$NAME" app.kinolune.passes | tr ':' '\n')
    acls=$(label "$NAME" app.kinolune.acls)
    if exists "$NAME"; then
        $DOCKER stop "$NAME" >/dev/null
        $DOCKER rm "$NAME" >/dev/null
    fi
    ! ours "$NAME-previous" || $DOCKER rm -f "$NAME-previous" >/dev/null 2>&1 || true
    firewall_close
    take_passes "$passes"
    close_disks
    if [ -n "$purge" ]; then
        $DOCKER volume rm "$NAME-data" "$NAME-keys" >/dev/null 2>"$work/rm" || true
        for v in "$NAME-data" "$NAME-keys"; do
            ! $DOCKER volume inspect "$v" >/dev/null 2>&1 || {
                cat "$work/rm" >&2
                die "the server is removed, but its data are still in the volume $v: see the message above" "сервер удалён, но его данные остались в томе $v: сообщение выше" "сервер видалено, але його дані лишилися в томі $v: повідомлення вище"
            }
        done
        say "Removed, together with all data." "Удалено вместе со всеми данными." "Видалено разом з усіма даними."
    else
        say "Removed. Your library and accounts stay in the Docker volumes $NAME-data and $NAME-keys:" \
            "Удалено. Медиатека и пользователи остались в томах Docker $NAME-data и $NAME-keys:" \
            "Видалено. Медіатека й користувачі лишилися в томах Docker $NAME-data і $NAME-keys:"
        say "install again to get them back, or end the command with  --docker --uninstall --purge  to delete them." \
            "установите снова, чтобы вернуть их, или закончите команду на  --docker --uninstall --purge , чтобы удалить." \
            "встановіть знову, щоб повернути їх, або закінчіть команду на  --docker --uninstall --purge , щоб видалити."
    fi
    [ "$(uname -s)" = Darwin ] || say "Docker itself stays." "Сам Docker остаётся." "Сам Docker лишається."
}

# ---------------------------------------------------------------- which way

# What there is of each kind to remove. Data count only when they would go.
service_there() {
    if [ -e "$UNIT" ] || [ -e "$STAMP" ]; then return 0; fi
    [ -n "$purge" ] && { [ -e "$DATA_DIR" ] || [ -L "$DATA_DIR" ] || [ -e "$CONF_DIR" ]; }
}
docker_there() {
    command -v docker >/dev/null 2>&1 || return 1
    # Stopped, or not allowed to look: it may be there, and guessing deletes.
    docker info >/dev/null 2>&1 || return 0
    if ours "$NAME" || ours "$NAME-previous"; then return 0; fi
    [ -n "$purge" ] && docker volume inspect "$NAME-data" >/dev/null 2>&1
}

choose_mode() {
    if [ -z "$mode" ] && [ "$action" = uninstall ]; then
        there=
        ! service_there || there=service
        if docker_there; then
            [ -z "$there" ] || die "which one? This computer has traces of both the system service and the server in Docker. End the command with --service or with --docker. Nothing was changed" \
                "какой из двух? На этом компьютере есть следы и службы, и сервера в Docker. Закончите команду на --service или --docker. Ничего не изменено" \
                "який із двох? На цьому комп’ютері є сліди і служби, і сервера в Docker. Закінчіть команду на --service або --docker. Нічого не змінено"
            there=docker
        fi
        mode=$there
    fi
    if [ -z "$mode" ]; then
        if [ -n "$version$from_file$from_image$with_vaapi" ] || [ -e "$UNIT" ]; then
            mode=service
        elif command -v docker >/dev/null 2>&1 && exists "$NAME"; then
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
    case $action in
    night)
        night_run
        exit
        ;;
    nightly)
        night_main
        exit
        ;;
    esac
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
    if [ "${whole:-1}" = 1 ]; then
        say_whole
    else
        say "  - its own user $SVC_USER: it reads your films and changes nothing" "  - отдельный пользователь $SVC_USER: он читает ваши фильмы и ничего не меняет" "  - окремий користувач $SVC_USER: він читає ваші фільми й нічого не змінює"
    fi
    say "  - only your home network can connect" "  - подключиться можно только из домашней сети" "  - під’єднатися можна лише з домашньої мережі"
    say "  Remove later: the same command with  --uninstall  at the end" "  Удалить потом: та же команда с  --uninstall  в конце" "  Видалити потім: та сама команда з  --uninstall  у кінці"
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
    keep_proxy
    self_file
    # sudo clears the environment: what concerns us goes along by name.
    as_root env LC_ALL="$locale" KINOLUNE_REPO="$REPO" KINOLUNE_INSTALLER_URL="$SELF_URL" \
        KINOLUNE_HEALTH_TIMEOUT="${KINOLUNE_HEALTH_TIMEOUT:-300}" WSL_DISTRO_NAME="${WSL_DISTRO_NAME:-}" \
        sh "$self" ${version:+--version "$version"} "$@" --service --planned
    exit 0
}

# $self: this script as a file, in $work when it came from a pipe.
self_file() {
    self=$0
    if ! script_is_file; then
        self=$work/install.sh
        curl -fsSL "$SELF_URL" -o "$self" 2>/dev/null || curl -fsSL "$SELF_URL_2" -o "$self" 2>/dev/null || : > "$self"
        # The whole of it: the last line is there.
        tail -n 1 "$self" | grep -q '^{ main "$@"; exit; }$' || die "cannot download the installer: check the internet connection and run this command again" \
            "не удалось скачать установщик: проверьте интернет и повторите команду" \
            "не вдалося завантажити інсталятор: перевірте інтернет і повторіть команду"
    fi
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
    # A folder with the files of a release, for the tests.
    [ -z "${KINOLUNE_RELEASES:-}" ] || { cp "$KINOLUNE_RELEASES/${1##*/}" "$2"; return; }
    retry_all=
    curl --help all 2>/dev/null | grep -q -- '--retry-all-errors' && retry_all=--retry-all-errors
    # shellcheck disable=SC2086 # $retry_all is one option or nothing
    curl -fsSL --proto '=https' --tlsv1.2 --retry 3 --retry-delay 5 $retry_all -o "$2" "$1"
}

latest_version() {
    curl -fsSL --proto '=https' --retry 3 -o "$work/releases" "https://api.github.com/repos/$REPO/releases?per_page=100" 2>/dev/null ||
        die "cannot ask GitHub for the last release: there is no connection, or it was asked too often from your address. Nothing was changed. Try again in an hour" \
            "не удалось узнать у GitHub последний выпуск: нет связи или с вашего адреса было слишком много запросов. Ничего не изменено. Повторите через час" \
            "не вдалося дізнатися в GitHub останній випуск: немає зв’язку або з вашої адреси було забагато запитів. Нічого не змінено. Повторіть за годину"
    version=$(sed -n 's/.*"tag_name": *"server-v\([^"]*\)".*/\1/p' "$work/releases" | head -n 1)
}

# Puts alpha-media (and the systemd files when the source has them) in $work/pkg.
get_from_release() {
    [ -n "$version" ] || latest_version
    [ -n "$version" ] || die "no server release (server-v*) found yet; use --from-image ghcr.io/denishumen/kinolune-server:edge or --from-file" \
        "выпуска сервера (server-v*) ещё нет; используйте --from-image ghcr.io/denishumen/kinolune-server:edge или --from-file" \
        "випуску сервера (server-v*) ще немає; скористайтеся --from-image ghcr.io/denishumen/kinolune-server:edge або --from-file"
    name=kinolune-server-$version-$target
    base=https://github.com/$REPO/releases/download/server-v$version
    step "Downloading Kinolune server $version ($target)" "Скачиваю сервер Kinolune $version ($target)" "Завантажую сервер Kinolune $version ($target)"
    fetch "$base/$name.tar.gz" "$work/$name.tar.gz"
    if [ -n "${KINOLUNE_SUMS:-}" ]; then cp "$KINOLUNE_SUMS" "$work/SHA256SUMS"; else fetch "$base/SHA256SUMS" "$work/SHA256SUMS"; fi
    # Every release has a signature: one that is not there is as bad as a wrong one.
    if [ -n "${KINOLUNE_SUMS:-}" ]; then
        : # At night the signature was checked already.
    elif command -v cosign >/dev/null 2>&1; then
        fetch "$base/SHA256SUMS.cosign.bundle" "$work/SHA256SUMS.cosign.bundle" ||
            die "the signature of SHA256SUMS cannot be downloaded: not installing" "не удалось скачать подпись SHA256SUMS: не устанавливаю" "не вдалося завантажити підпис SHA256SUMS: не встановлюю"
        cosign verify-blob --bundle "$work/SHA256SUMS.cosign.bundle" \
            --certificate-oidc-issuer https://token.actions.githubusercontent.com \
            --certificate-identity-regexp "^https://github.com/$REPO/\.github/workflows/server\.yml@" \
            "$work/SHA256SUMS" >/dev/null 2>&1 ||
            die "the signature of SHA256SUMS does not verify: not installing" "подпись SHA256SUMS не сходится: не устанавливаю" "підпис SHA256SUMS не збігається: не встановлюю"
        say "  signature of SHA256SUMS: ok (cosign)" "  подпись SHA256SUMS: в порядке (cosign)" "  підпис SHA256SUMS: гаразд (cosign)"
    else
        say "  cosign is not installed: the signature is not checked, SHA-256 only" "  cosign не установлен: подпись не проверяется, только SHA-256" "  cosign не встановлено: підпис не перевіряється, лише SHA-256"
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
    if script_is_file; then
        here=$(cd "$(dirname "$0")" && pwd)
        # In a shared folder somebody else could have put them beside it.
        for f in "$here/systemd" "$here/systemd"/*; do
            [ "$(stat -c %u "$f" 2>/dev/null)" = "$(stat -c %u "$0")" ] || { here=; break; }
        done
    fi
    for f in kinolune-server.service kinolune-server-keeper.service kinolune-server.sysusers; do
        [ -f "$work/pkg/$f" ] && continue
        if [ -n "$here" ] && [ -f "$here/systemd/$f" ]; then
            cp "$here/systemd/$f" "$work/pkg/$f"
        else
            ref=main
            [ -n "$version" ] && [ -z "$from_file$from_image" ] && ref=server-v$version
            # A release from before the keeper has none (SRV-030).
            fetch "https://raw.githubusercontent.com/$REPO/$ref/packaging/server/systemd/$f" "$work/pkg/$f" ||
                [ "$f" = kinolune-server-keeper.service ] || return 1
        fi
    done
}

# What the settings say: «host:port», or nothing.
listen_value() {
    [ ! -r "$ENV_FILE" ] || sed -n 's/^ALPHA_MEDIA_LISTEN=//p' "$ENV_FILE" | tail -n 1 | tr -d "\"' \t\r"
}
listen_port() {
    p=$(listen_value)
    p=${p##*:}
    case $p in '' | *[!0-9]*) p=$PORT ;; esac
    echo "$p"
}
# Sets $port, and $at: a server told to listen on one address answers there.
where_it_listens() {
    port=$(listen_port)
    at=$(listen_value)
    at=${at%:*}
    only_here=
    case $at in
    '' | 0.0.0.0 | '[::]') at=127.0.0.1 ;;
    127.* | '[::1]') only_here=1 ;;
    esac
    clients=
    [ ! -r "$ENV_FILE" ] || clients=$(sed -n 's/^ALPHA_MEDIA_CLIENTS=//p' "$ENV_FILE" | tail -n 1 | tr -d "\"' \t\r")
    [ "$clients" != local ] || only_here=1
}

# Runs a command as the user of the server. The fallback is for a system
# without runuser (Fedora in a container); systemd reads $ in its arguments.
as_server() {
    if command -v runuser >/dev/null 2>&1; then
        runuser -u "$SVC_USER" -- "$@"
    else
        for a in "$@"; do
            shift
            set -- "$@" "$(printf '%s' "$a" | sed 's/\$/$$/g')"
        done
        systemd-run --quiet --wait --pipe --collect -p User="$SVC_USER" -- "$@"
    fi
}

# ---------------------------------------------------------------- uninstall

# The service, the program and what was opened for it; not the data, and not
# the drop-ins the person wrote.
service_remove() {
    nightly_off
    systemctl disable --now "$SERVICE" >/dev/null 2>&1 || true
    firewall_close
    pass_user=$SVC_USER
    TMPFILES=/etc/tmpfiles.d/$SERVICE.conf
    [ ! -r "$ACLS" ] || acls=$(cat "$ACLS")
    [ ! -r "$PASSES" ] || take_passes "$(cat "$PASSES")"
    [ ! -r "$NAMED" ] || while IFS= read -r d; do
        [ ! -d "$d" ] || calm "$d"
        [ ! -d "$d" ] || setfacl -R -x "u:$SVC_USER" "$d" 2>/dev/null || true
    done < "$NAMED"
    close_disks
    systemctl stop "$SERVICE-keeper" >/dev/null 2>&1 || true
    rm -f "$UNIT" "$KEEPER_UNIT" "$BIN" "$BIN.new" "$STAMP" "$SECRETS_DROPIN" "$FOLDERS_DROPIN" "$PASSES" "$ACLS" "$CHOSEN" "$NAMED"
    rm -rf "$BUNDLE" "$BUNDLE.new" "$OLD" "$OLD.new"
    rmdir "${SECRETS_DROPIN%/*}" 2>/dev/null || true
    systemctl daemon-reload
    systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
}

# Deleting must not reach the films: a disk or a folder connected inside the
# folder of the server, or the whole of it being a link to elsewhere.
purge_is_safe() {
    for d in "$DATA_DIR" "$CONF_DIR"; do
        if [ -L "$d" ] && [ -e "$d" ]; then
            die "$d is a link to $(readlink -f "$d"). Look what is in that folder, delete the server's data there yourself, then the link, and run this command again. Nothing was changed" \
                "$d — это ссылка на $(readlink -f "$d"). Посмотрите, что лежит в этой папке, сами удалите там данные сервера, потом ссылку, и повторите команду. Ничего не изменено" \
                "$d — це посилання на $(readlink -f "$d"). Подивіться, що лежить у цій теці, самі видаліть там дані сервера, потім посилання, і повторіть команду. Нічого не змінено"
        fi
        # Field 5 is the mount point, with a space written as \040.
        inside=$(while read -r _ _ _ _ m _; do
            m=$(printf '%b' "$m")
            case $m in "$d" | "$d"/*) printf '%s ' "$m" ;; esac
        done < /proc/self/mountinfo) ||
            die "cannot see what is mounted: nothing was deleted" "не удалось узнать, что подключено: ничего не удалено" "не вдалося дізнатися, що під’єднано: нічого не видалено"
        [ -z "$inside" ] || die "a disk or another folder is connected at $inside and deleting would delete what is on it. Disconnect it (sudo umount) and run this command again. Nothing was changed" \
            "в $inside подключён диск или другая папка: удаление стёрло бы и то, что там. Отключите его (sudo umount) и повторите команду. Ничего не изменено" \
            "у $inside під’єднано диск або іншу теку: видалення стерло б і те, що там. Від’єднайте його (sudo umount) і повторіть команду. Нічого не змінено"
    done
}

service_purge() {
    rm -rf --one-file-system "$DATA_DIR" "$CONF_DIR" "$SYSUSERS" "$KEPT" "$KEPT.new" "$KEPT.done" /var/lib/"$SERVICE".saved-* || true
    userdel "$SVC_USER" >/dev/null 2>&1 || true
    for d in "$DATA_DIR" "$CONF_DIR"; do
        if [ -e "$d" ] || [ -L "$d" ]; then
            die "the server is removed, but $d could not be deleted: see the message above" "сервер удалён, но удалить $d не вышло: сообщение выше" "сервер видалено, але видалити $d не вдалося: повідомлення вище"
        fi
    done
}

service_uninstall() {
    if [ ! -e "$UNIT" ] && [ ! -e "$BIN" ] && [ -z "$purge" ]; then
        say "Kinolune server is not installed." "Сервер Kinolune не установлен." "Сервер Kinolune не встановлено."
        return 0
    fi
    if [ -n "$purge" ]; then
        purge_is_safe
    elif [ -d "$OLD" ]; then
        # An update was interrupted: the data that stay must be whole.
        service_recover
    fi
    if [ -n "$purge" ] && [ -z "$yes" ]; then
        if has_tty; then
            say "Delete EVERYTHING in $DATA_DIR and $CONF_DIR (library database, settings, users, keys)? Type yes:" \
                "Удалить ВСЁ, что лежит в $DATA_DIR и $CONF_DIR (база медиатеки, настройки, пользователи, ключи)? Введите yes:" \
                "Видалити ВСЕ, що лежить у $DATA_DIR і $CONF_DIR (база медіатеки, налаштування, користувачі, ключі)? Введіть yes:"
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
        say "install again to get them back, or end the command with  --service --uninstall --purge  to delete them." \
            "установите снова, чтобы вернуть их, или закончите команду на  --service --uninstall --purge , чтобы удалить." \
            "встановіть знову, щоб повернути їх, або закінчіть команду на  --service --uninstall --purge , щоб видалити."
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

# Copies the data to $KEPT: read by the user of the server, kept by root.
service_keep_data() {
    [ -d "$DATA_DIR" ] || return 0
    rm -rf "$KEPT" "$KEPT.new" "$KEPT.done"
    [ -n "$recovered" ] || as_server sh -c "$PRUNE_FAILED" sh "$DATA_DIR" || true
    # shellcheck disable=SC2016 # these expand in the inner shell
    need=$(as_server sh -c 'cd "$1" && need=1024 && for f in *; do [ ! -f "$f" ] || need=$((need + $(wc -c < "$f") / 1024 + 4)); done; echo "$need"' sh "$DATA_DIR") || return 1
    free=$(df -Pk "${KEPT%/*}" | { read -r _; read -r _ _ _ free _; echo "$free"; })
    [ "$free" -gt "$need" ] || return 28
    mkdir -m 0700 "$KEPT.new" || return 1
    # shellcheck disable=SC2016
    as_server sh -c 'cd "$1" && shift && for f in *; do if [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ]; then set -- "$@" "./$f"; fi; done
        [ $# -eq 0 ] || exec tar -cf - -- "$@"' sh "$DATA_DIR" > "$KEPT.new/data.tar" || return 1
    sync
    mv "$KEPT.new" "$KEPT"
}

# Puts the copy back: what the failed version left goes aside first.
service_data_back() {
    [ -d "$KEPT" ] || return 0
    aside=$(failed_name)
    as_server sh -c "$SET_ASIDE" sh "$DATA_DIR" "$aside" || return 1
    if [ -s "$KEPT/data.tar" ]; then
        # No room for both: the version that never worked gives way.
        as_server tar -xpf - -C "$DATA_DIR" < "$KEPT/data.tar" || {
            as_server rm -rf "$DATA_DIR/$aside"
            as_server tar -xpf - -C "$DATA_DIR" < "$KEPT/data.tar" || return 1
        }
    fi
    sync
    mv "$KEPT" "$KEPT.done"
    rm -rf "$KEPT.done"
}

# The program that is in place is still the old one.
old_program_here() { cmp -s "$BIN" "$OLD/alpha-media"; }

# Puts the server from $OLD back. $data_back: the new one has worked on the
# data. Every step can be cut short and done again; until the data are whole
# the service does not start with the computer.
service_back() {
    # The keeper of the new version as well: it is the same program, as root.
    systemctl stop "$SERVICE" "$SERVICE-keeper" >/dev/null 2>&1 || true
    if [ -n "$data_back" ]; then
        : > "$OLD/restoring"
        systemctl disable "$SERVICE" >/dev/null 2>&1 || true
        service_data_back || {
            say "The data could not be put back: is the disk full? The copy is safe in $KEPT. Free some space and run this command again." \
                "Не удалось вернуть данные: диск заполнен? Копия цела, она в $KEPT. Освободите место и повторите команду." \
                "Не вдалося повернути дані: диск заповнено? Копія ціла, вона в $KEPT. Звільніть місце й повторіть команду." >&2
            return 1
        }
    fi
    if [ -d "$OLD/bundle" ]; then
        rm -rf "$BUNDLE"
        mv "$OLD/bundle" "$BUNDLE" || true
    fi
    cp -p "$OLD/alpha-media" "$BIN.new" && mv -f "$BIN.new" "$BIN" || true
    cp -p "$OLD/unit" "$UNIT" || true
    if [ -f "$OLD/keeper-unit" ]; then cp -p "$OLD/keeper-unit" "$KEEPER_UNIT" || true; else rm -f "$KEEPER_UNIT"; fi
    [ ! -f "$OLD/env" ] || cat "$OLD/env" > "$ENV_FILE" || true
    [ ! -f "$OLD/stamp" ] || cp -p "$OLD/stamp" "$STAMP" || true
    systemctl daemon-reload || true
    systemctl reset-failed "$SERVICE" "$SERVICE-keeper" >/dev/null 2>&1 || true
    systemctl enable "$SERVICE" >/dev/null 2>&1 || true
    rm -rf "$OLD.done"
    mv "$OLD" "$OLD.done" && rm -rf "$OLD.done"
    rm -rf "$KEPT"
    systemctl start "$SERVICE" || true
    where_it_listens
    old_is_back service_alive
}

# Puts the server back as it was before this run.
service_undo() {
    close_new
    [ ! -e "$work/passes.before" ] || cat "$work/passes.before" > "$PASSES"
    [ ! -e "$work/acls.before" ] || cat "$work/acls.before" > "$ACLS"
    for g in $left; do usermod -aG "$g" "$SVC_USER" || true; done
    [ ! -e "$work/chosen.before" ] || cat "$work/chosen.before" > "$CHOSEN"
    [ ! -e "$work/named.before" ] || cat "$work/named.before" > "$NAMED"
    if [ -z "$old_version" ]; then
        # The first install: away with what this run added, and nothing else.
        systemctl disable --now "$SERVICE" >/dev/null 2>&1 || true
        systemctl stop "$SERVICE-keeper" >/dev/null 2>&1 || true
        # shellcheck disable=SC2086 # paths of ours, without spaces
        [ -z "$added" ] || rm -rf --one-file-system $added
        [ ! -f "$work/env.before" ] || cat "$work/env.before" > "$ENV_FILE"
        [ -z "$added_user" ] || userdel "$SVC_USER" >/dev/null 2>&1 || true
        systemctl daemon-reload || true
        systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
        say "What this run added is removed again." "То, что добавил этот запуск, убрано." "Те, що додав цей запуск, прибрано." >&2
    elif [ -d "$OLD" ]; then
        data_back=1
        ! old_program_here || data_back=
        service_back || true
    else
        rm -rf "$OLD.new" "$KEPT" "$KEPT.new"
        systemctl start "$SERVICE" || true
        where_it_listens
        old_is_back service_alive
    fi
}

# The last update was cut short. Whichever server has worked on the data since
# then goes on with them; the copy comes back only when the new one never worked.
service_recover() {
    rm -rf "$OLD.new" "$OLD.done" "$KEPT.new"
    [ -d "$OLD" ] || return 0
    data_back=1
    if [ -e "$OLD/restoring" ]; then
        :
    elif old_program_here; then
        data_back=
    else
        step "The last update was interrupted: looking whether the new server works" "Прошлое обновление прервалось: проверяю, работает ли новый сервер" "Минуле оновлення перервалося: перевіряю, чи працює новий сервер"
        where_it_listens
        systemctl -q is-active "$SERVICE" || {
            systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
            systemctl start "$SERVICE" >/dev/null 2>&1 || true
        }
        if wait_health service_alive; then
            rm -rf "$OLD" "$KEPT"
            return 0
        fi
        if [ -d "$KEPT" ] && journalctl -u "$SERVICE" --no-pager --since "@$(stat -c %Y "$KEPT")" 2>/dev/null | grep -q listening; then
            # It worked before it broke, and people may have used it.
            saved=/var/lib/$SERVICE.saved-before-update-$(date +%Y%m%d-%H%M%S)
            mv "$KEPT" "$saved"
            say "The new server worked and stopped working: its data stay. The copy from before the update is in $saved." \
                "Новый сервер работал и перестал: его данные остаются. Копия, сделанная до обновления, лежит в $saved." \
                "Новий сервер працював і перестав: його дані лишаються. Копія, зроблена до оновлення, лежить у $saved."
            rm -rf "$OLD"
            return 0
        fi
    fi
    recovered=1
    step "The last update was interrupted: bringing the server back first" "Прошлое обновление прервалось: сначала возвращаю сервер" "Минуле оновлення перервалося: спершу повертаю сервер"
    service_back || exit 1
}

# Copies the program and the settings of the working server to $OLD, complete
# or not at all; its libraries move there when the new ones are ready.
service_keep_old() {
    mkdir -m 0700 "$OLD.new"
    cp -p "$BIN" "$OLD.new/alpha-media"
    cp -p "$UNIT" "$OLD.new/unit"
    [ ! -f "$KEEPER_UNIT" ] || cp -p "$KEEPER_UNIT" "$OLD.new/keeper-unit"
    # The settings only if this run is about to change them.
    [ -z "$new_port" ] || [ ! -f "$ENV_FILE" ] || cp -p "$ENV_FILE" "$OLD.new/env"
    [ ! -f "$STAMP" ] || cp -p "$STAMP" "$OLD.new/stamp"
    sync
    mv "$OLD.new" "$OLD"
}

# A first install: what is not here yet is ours to remove if it fails.
remember_added() {
    added=
    added_user=
    getent passwd "$SVC_USER" >/dev/null || added_user=1
    for f in "$DATA_DIR" "$SYSUSERS" "$ENV_FILE" "$SECRETS_KEY" "$CONF_DIR" "${SECRETS_DROPIN%/*}" "$FOLDERS_DROPIN" "$CHOSEN" "$PASSES" "$ACLS" "$NAMED"; do
        [ -e "$f" ] || [ -L "$f" ] || added="$added $f"
    done
    if [ ! -e "$STAMP" ]; then
        for f in "$BIN" "$BUNDLE" "$UNIT"; do
            [ ! -e "$f" ] || die "$f is here, and this script did not install it: move it away and run this command again. Nothing was changed" \
                "$f уже есть, и ставил его не этот скрипт: уберите его и повторите команду. Ничего не изменено" \
                "$f вже є, і встановлював його не цей скрипт: приберіть його й повторіть команду. Нічого не змінено"
        done
    fi
    added="$added $BIN $BIN.new $BUNDLE $BUNDLE.new $UNIT $KEEPER_UNIT $STAMP $SECRETS_DROPIN"
}

# What setfacl -R would wake up in the tree $1 (see held_back) is put to rest.
calm() {
    n=$(pass_number) || return 0
    getfacl -RPpsn "$1" 2>/dev/null |
        awk '/^# file: / { f = substr($0, 9) } /^(user|group):.*#effective:/ && f != p { print f; p = f }' |
        while IFS= read -r f; do
            [ -e "$f" ] && [ ! -L "$f" ] || continue
            held=$(held_back "$f" "$n")
            [ -z "$held" ] || setfacl -n -m "${held%,}" "$f" < /dev/null || true
        done
}

# --media: the server must be able to open every folder on the way. What it
# gets there goes to $PASSES, to be taken back one day.
media_rights() {
    old_ifs=$IFS
    IFS='
'
    for d in $media; do
        command -v setfacl >/dev/null 2>&1 || pkg_install acl || true
        up=$d
        while up=${up%/*} && [ -n "$up" ]; do
            as_server test -x "$up" || give_pass "$up" x || true
            case $up in */*) ;; *) break ;; esac
        done
        calm "$d"
        setfacl -R -m "u:$SVC_USER:rX" "$d" 2>/dev/null ||
            say "  could not give the server access to $d" "  не удалось дать серверу доступ к $d" "  не вдалося дати серверу доступ до $d"
    done
    IFS=$old_ifs
    printf '%s' "$passes" > "$PASSES"
    printf '%s' "$acls" > "$ACLS"
}

# Out of the groups of people that an earlier run put the server into: with
# the whole computer in sight they would open private files and the sockets of
# programs. $1: a group that goes even if nobody is seen to have it.
leave_groups() {
    left=
    own=$(id -g "$SVC_USER")
    for g in $(id -G "$SVC_USER"); do
        [ "$g" != "$own" ] || continue
        [ "$g" = "$1" ] || getent passwd | awk -F: -v g="$g" '$4 == g && $3 >= 1000 && $3 < 60000 { f = 1 } END { exit !f }' || continue
        name=$(getent group "$g" | cut -d : -f 1)
        gpasswd -d "$SVC_USER" "$name" >/dev/null 2>&1 && left="$left $name" || true
    done
}

# The settings of the service about folders. Somebody who gave it folders to
# write to by hand (ReadWritePaths) keeps them.
unit_value() { printf '%s' "$1" | sed -e 's/%/%%/g' -e 's/[\\"]/\\&/g'; }
folders_dropin() {
    if [ -f "$loader" ]; then set -- "$loader" --library-path "$work/pkg/bundle/lib" "$work/pkg/alpha-media"; else set -- "$work/pkg/alpha-media"; fi
    {
        echo "# Written by install-server.sh (SRV-028), again at every update."
        echo "[Service]"
        home=$(person_home)
        [ "$whole" != 1 ] || [ -z "$home" ] || printf 'Environment="ALPHA_MEDIA_HOME=%s"\n' "$(unit_value "$home")"
        echo "Environment=ALPHA_MEDIA_PASS=$pass_by"
        printf 'Environment="ALPHA_MEDIA_INSTALL_COMMAND=%s"\n' "$(unit_value "curl -fsSL $SELF_URL | sh -s -- --service")"
        # The folders the person named: the only ones, or beside the rest.
        folders=$(sed '/^$/d' "$NAMED" 2>/dev/null | tr '\n' ':' | sed 's/:$//') || folders=
        if [ -n "$folders" ]; then
            [ "$whole" != 1 ] || { folders=/:$folders; echo "Environment=ALPHA_MEDIA_WHOLE_COMPUTER=on"; }
            printf 'Environment="ALPHA_MEDIA_ROOTS=%s"\n' "$(unit_value "$folders")"
        fi
        if grep -rqs '^ *ReadWritePaths=' "${FOLDERS_DROPIN%/*}"; then
            echo "# You named folders to write to (ReadWritePaths)."
            echo "Environment=ALPHA_MEDIA_READ_ONLY=off"
        elif timeout 10 "$@" can-lock >/dev/null 2>&1; then
            echo "# A disk plugged in later cannot be changed either (Landlock)."
            echo "Environment=ALPHA_MEDIA_READ_ONLY=on"
        else
            echo "# No Landlock here: a disk plugged in later could be changed, so it is seen"
            echo "# after a restart of the service only."
            echo "MountFlags=private"
        fi
    } > "$FOLDERS_DROPIN"
    chmod 0644 "$FOLDERS_DROPIN"
}

service_install() {
    # Not /tmp: it is often memory, and the server is 130 MB unpacked.
    work=$(mktemp -d "/var/tmp/$SERVICE.XXXXXX")
    find_distro
    deps
    recovered=
    service_recover
    old_version=
    if [ -x "$BIN" ] && [ -e "$UNIT" ]; then
        old_version=$(sed -n 's/^install-server.sh //p' "$STAMP" 2>/dev/null) || old_version=
        [ -n "$old_version" ] || old_version=$("$BIN" --version 2>/dev/null | sed 's/.* //') || old_version=unknown
    fi
    [ -n "$old_version" ] || remember_added
    # What can stop us stops us now, before anything is changed. A new server
    # on a taken port moves to the next free one; --port changes it.
    where_it_listens
    old_port=$port
    new_port=
    if [ -z "$old_version" ] && [ "$port" = "$PORT" ] || [ -n "$port_wanted" ] && [ "$port_wanted" != "$port" ]; then
        pick_port
        [ "$port" = "$(listen_port)" ] || new_port=$port
    fi
    need_space /var/lib 500
    need_space /usr/local 300
    if [ -n "$old_version" ]; then ask_whole "$(cat "$CHOSEN" 2>/dev/null)"; else whole=${whole:-1}; fi
    pass_user=$SVC_USER
    TMPFILES=/etc/tmpfiles.d/$SERVICE.conf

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

    # The user, the folders and the rights first: the server works meanwhile.
    undo=service_undo
    [ -n "$old_version" ] || step "Creating the user $SVC_USER and $DATA_DIR" "Создаю пользователя $SVC_USER и $DATA_DIR" "Створюю користувача $SVC_USER і $DATA_DIR"
    install -D -m 0644 "$work/pkg/kinolune-server.sysusers" "$SYSUSERS"
    if command -v systemd-sysusers >/dev/null 2>&1; then
        systemd-sysusers "$SYSUSERS" >/dev/null 2>&1
    else
        getent group "$SVC_USER" >/dev/null || groupadd --system "$SVC_USER"
        getent passwd "$SVC_USER" >/dev/null ||
            useradd --system --gid "$SVC_USER" --home-dir "$DATA_DIR" --shell /usr/sbin/nologin --comment "Kinolune media server" "$SVC_USER"
        for g in video render cdrom; do getent group "$g" >/dev/null && usermod -aG "$g" "$SVC_USER" || true; done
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

    # --media: the server reads what the group of whoever runs this may read.
    # With the whole computer it stays out of it (see leave_groups).
    if [ "$whole" = 1 ]; then
        g=
        [ -z "${SUDO_USER:-}" ] || [ "$SUDO_USER" = root ] || g=$(id -g "$SUDO_USER" 2>/dev/null) || g=
        leave_groups "$g"
    elif [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        group=$(id -gn "$SUDO_USER" 2>/dev/null) || group=
        ! harmless_group "$(id -g "$SUDO_USER" 2>/dev/null)" || usermod -aG "$group" "$SVC_USER"
    fi
    if [ -r "$PASSES" ]; then
        passes=$(cat "$PASSES")
        [ -z "$passes" ] || passes="$passes
"
        cp "$PASSES" "$work/passes.before"
    fi
    if [ -r "$ACLS" ]; then
        acls=$(cat "$ACLS")
        [ -z "$acls" ] || acls="$acls
"
        cp "$ACLS" "$work/acls.before"
    fi
    named_before=
    [ "$(cat "$CHOSEN" 2>/dev/null)" != 0 ] || named_before=$(cat "$NAMED" 2>/dev/null) || named_before=
    [ -z "$old_version" ] || cat "$CHOSEN" > "$work/chosen.before" 2>/dev/null || true
    command -v sudo >/dev/null 2>&1 || pass_by=root
    if [ "$whole" = 1 ]; then open_folders ""; fi
    printf '%s\n' "$whole" > "$CHOSEN"
    [ ! -e "$NAMED" ] || cp "$NAMED" "$work/named.before"
    [ -z "$media" ] || printf '%s' "$media" > "$NAMED"
    media_rights
    if [ -n "$old_version" ]; then
        still_free
        step "Updating" "Обновляю" "Оновлюю"
        systemctl stop "$SERVICE"
        systemctl stop "$SERVICE-keeper" >/dev/null 2>&1 || true
        service_keep_data || no_copy $?
        service_keep_old
    fi
    # Before the program: it says whose the program is, if the light goes out.
    printf 'install-server.sh %s\n' "$new_version" > "$STAMP"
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

    if [ -n "$new_port" ]; then
        # The port and nothing else: who may reach the server is not ours to change.
        host=$(listen_value)
        host=${host%:*}
        [ -n "$old_version" ] || cp -p "$ENV_FILE" "$work/env.before"
        sed '/^ALPHA_MEDIA_LISTEN=/d' "$ENV_FILE" > "$work/env"
        echo "ALPHA_MEDIA_LISTEN=${host:-0.0.0.0}:$new_port" >> "$work/env"
        cat "$work/env" > "$ENV_FILE"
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
    folders_dropin

    step "Installing the service $SERVICE" "Устанавливаю службу $SERVICE" "Встановлюю службу $SERVICE"
    install -m 0755 "$work/pkg/alpha-media" "$BIN.new"
    mv -f "$BIN.new" "$BIN"
    install -m 0644 "$work/pkg/kinolune-server.service" "$UNIT"
    [ ! -f "$work/pkg/kinolune-server-keeper.service" ] || install -m 0644 "$work/pkg/kinolune-server-keeper.service" "$KEEPER_UNIT"
    systemctl daemon-reload
    systemctl enable "$SERVICE" >/dev/null 2>&1
    # The restarts of a server that kept falling over are not those of this one.
    systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
    systemctl start "$SERVICE"
    where_it_listens

    step "Waiting for the server to answer" "Жду, пока сервер ответит" "Чекаю, поки сервер відповість"
    if ! wait_health service_alive; then
        journalctl -u "$SERVICE" --no-pager -n 30 >&2 || true
        [ -z "$old_version" ] || did_not_start
        [ -z "$old_version" ] || die "the new version did not start: see the log above" "новая версия не запустилась: журнал выше" "нова версія не запустилася: журнал вище"
        die "the server did not start: see the log above" "сервер не запустился: журнал выше" "сервер не запустився: журнал вище"
    fi
    undo=
    rm -rf "$OLD" "$KEPT"
    # Back to a few folders: they have rights of their own.
    if [ -n "$old_version" ] && [ "$whole" = 0 ]; then
        take_passes "$passes"
        passes=
        acls=
        close_disks
        media=$(cat "$NAMED" 2>/dev/null) || media=
        media_rights
    fi
    if [ -z "$old_version" ]; then firewall_open
    elif [ "$port" != "$old_port" ]; then firewall_move
    fi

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
    code=$(as_server cat "$code_file" 2>/dev/null | tr -d '[:space:]') || code=
    finish "$BIN" "$code" "sudo cat $code_file"
    if [ "$whole" = 1 ]; then meant="$(person_home)
$media
$named_before"; else meant=$media; fi
    say_closed "$meant" "$BIN" as_server env "ALPHA_MEDIA_PASS=$pass_by"
    ! grep -q '^MountFlags' "$FOLDERS_DROPIN" ||
        say "A disk that you plug in later is seen after a restart of the server: sudo systemctl restart $SERVICE" \
            "Диск, который вы подключите позже, сервер увидит после перезапуска: sudo systemctl restart $SERVICE" \
            "Диск, який ви під’єднаєте пізніше, сервер побачить після перезапуску: sudo systemctl restart $SERVICE"
}

# ---------------------------------------------------------------- at night

# `--nightly on` (SRV-035): a timer of this computer runs a copy of this
# script every night. The server cannot do it: it has no right to replace
# itself, and must not have one. Nobody is asked at night, so what it installs
# has to be signed by our release, and nobody may be watching.
NIGHT=/usr/local/lib/kinolune-server-night
NIGHT_UNIT=/etc/systemd/system/kinolune-server-night
# What the server shows about it, in its data, and the switch it sets there.
NIGHT_STATE=night-update.json
NIGHT_OFF=night-update.off
# sigstore/cosign v2.6.5, the one that signs our releases.
COSIGN_URL=https://github.com/sigstore/cosign/releases/download/v2.6.5/cosign-linux
COSIGN_AMD64=c3b4f5410e608af03a5eb0aaac84a4313d8da131248e08ff1759ac70c79d1644
COSIGN_ARM64=426193b4c5da4d4d643e822f48fe0cc8a476ca1782a272704831f5a0cef716d7
SIGNER="^https://github.com/$REPO/\.github/workflows/server\.yml@"

nightly_on() {
    systemd_here || die "there is no systemd here, and the nightly update needs its timer" \
        "здесь нет systemd, а ночному обновлению нужен его таймер" \
        "тут немає systemd, а нічному оновленню потрібен його таймер"
    night_arch >/dev/null
    night_server || die "there is no Kinolune server here yet: install it first" "сервера Kinolune здесь ещё нет: сначала установите его" "сервера Kinolune тут ще немає: спершу встановіть його"
    install -d -m 0755 "$NIGHT"
    cat "$1" > "$NIGHT/install-server.sh.new"
    mv -f "$NIGHT/install-server.sh.new" "$NIGHT/install-server.sh"
    cat > "$NIGHT_UNIT.service" <<UNIT
# Written by install-server.sh --nightly on (SRV-035); --nightly off removes it.
[Unit]
Description=Nightly update of the Kinolune server
Wants=network-online.target
After=network-online.target docker.service

[Service]
Type=oneshot
Environment=LC_ALL=$locale KINOLUNE_NAME=$NAME
ExecStart=/bin/sh $NIGHT/install-server.sh --$mode --night-run
TimeoutStartSec=6h
Nice=10
IOSchedulingClass=idle
UNIT
    cat > "$NIGHT_UNIT.timer" <<'UNIT'
# Written by install-server.sh --nightly on (SRV-035); --nightly off removes it.
[Unit]
Description=Nightly update of the Kinolune server

[Timer]
# Not everybody at once.
OnCalendar=*-*-* 03:00
RandomizedDelaySec=2h

[Install]
WantedBy=timers.target
UNIT
    systemctl daemon-reload
    systemctl enable --now "${NIGHT_UNIT##*/}.timer" >/dev/null 2>&1
    in_server_data "rm -f \"\$1/$NIGHT_OFF\"" || true
    night_says on "$(night_version)" ""
    say "The server updates itself from now on, between 3 and 5 at night, when nobody is watching. Turn it off: the same command with  --nightly off" \
        "Теперь сервер обновляется сам, между 3 и 5 часами ночи, когда никто не смотрит. Выключить: та же команда с  --nightly off" \
        "Тепер сервер оновлюється сам, між 3 і 5 годинами ночі, коли ніхто не дивиться. Вимкнути: та сама команда з  --nightly off"
}

# --nightly: the timer belongs to root.
night_main() {
    work=$(mktemp -d)
    self_file
    if [ "$(id -u)" -ne 0 ]; then
        can_be_root
        as_root env LC_ALL="$locale" KINOLUNE_NAME="$NAME" sh "$self" --nightly "$nightly" "--$mode"
        return 0
    fi
    [ "$mode" != docker ] || docker_ready
    lock
    if [ "$nightly" = on ]; then
        nightly_on "$self"
    else
        nightly_off
        say "The server does not update itself at night any more." "Ночью сервер больше сам не обновляется." "Вночі сервер більше сам не оновлюється."
    fi
}

# Also a part of --uninstall: quiet when there was nothing.
nightly_off() {
    [ -e "$NIGHT_UNIT.timer" ] || [ -d "$NIGHT" ] || return 0
    as_root systemctl disable --now "${NIGHT_UNIT##*/}.timer" >/dev/null 2>&1 || true
    as_root rm -rf "$NIGHT" "$NIGHT_UNIT.timer" "$NIGHT_UNIT.service" || true
    as_root systemctl daemon-reload >/dev/null 2>&1 || true
    ! night_server || in_server_data "rm -f \"\$1/$NIGHT_STATE\" \"\$1/$NIGHT_OFF\"" || true
}

night_arch() {
    case $(uname -m) in
    x86_64) echo amd64 "$COSIGN_AMD64" ;;
    aarch64) echo arm64 "$COSIGN_ARM64" ;;
    *) die "the nightly update works on x86_64 and aarch64 only" "ночное обновление работает только на x86_64 и aarch64" "нічне оновлення працює лише на x86_64 і aarch64" ;;
    esac
}

# The server is there; for Docker, where its data are.
night_server() {
    if [ "$mode" = service ]; then
        [ -x "$BIN" ] && [ -e "$UNIT" ]
        return
    fi
    exists "$NAME" || return 1
    data_mount=$(data_place)
    data_user=$(data_owner)
    [ -n "$data_mount" ]
}

# Runs $1 with the data folder as its $1, as the user of the server.
in_server_data() {
    if [ "$mode" = service ]; then as_server sh -c "$1" sh "$DATA_DIR"; else in_data "$(of .Image "$NAME")" "$1"; fi
}

# The number of the installed release; nothing for other builds.
night_version() {
    if [ "$mode" = service ]; then
        v=$(sed -n 's/^install-server.sh //p' "$STAMP" 2>/dev/null) || v=
    else
        v=$($DOCKER image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$(of .Image "$NAME")" 2>/dev/null) || v=
    fi
    case $v in [0-9]*.[0-9]*.[0-9]*) printf '%s' "$v" | tr -cd '0-9A-Za-z.-' ;; esac
}

# $1: on, current, updated, failed, busy, unverified or unreachable, $2: the
# version before, $3: the other one. The server shows it.
night_says() {
    in_server_data "umask 027; printf '{\"result\":\"%s\",\"from\":\"%s\",\"to\":\"%s\",\"at\":%s}\n' '$1' '$2' '$3' '$(date +%s)' > \"\$1/$NIGHT_STATE.new\" && mv -f \"\$1/$NIGHT_STATE.new\" \"\$1/$NIGHT_STATE\"" || true
}

# Nobody is watching, recording or downloading, and the library is not being
# read. A server that does not say so counts as busy.
night_free() {
    where=/api/v1/system/activity
    if [ "$mode" = service ]; then
        where_it_listens
        said=$(local_curl -fs --max-time 5 "http://$at:$port$where" 2>/dev/null) || said=
    else
        # From inside: behind a bridge the server answers nobody else.
        # shellcheck disable=SC2016 # expands in the container
        said=$($DOCKER exec "$NAME" /bin/sh -c 'a=${ALPHA_MEDIA_LISTEN:-:8487}; h=${a%:*}; case $h in ""|0.0.0.0|"[::]") h=127.0.0.1 ;; esac; wget -q -T 5 -O - "http://$h:${a##*:}$1"' sh "$where" 2>/dev/null) || said=
    fi
    printf '%s' "$said" | grep -q '"busy":false'
}

# The last look, right before the server stops: at night only.
still_free() {
    [ -n "${KINOLUNE_NIGHT:-}" ] || return 0
    night_free || {
        say "Somebody uses the server now: another night." "Сервером сейчас пользуются: в другую ночь." "Сервером зараз користуються: іншої ночі."
        exit 75
    }
}

# For the nightly run: it does not try this version again.
did_not_start() { [ -z "${KINOLUNE_NIGHT:-}" ] || : > "$NIGHT/did-not-start"; }

# The newest release, if it is newer than $1. A released version does not go
# over to test versions.
night_newer() {
    fetch "https://api.github.com/repos/$REPO/releases?per_page=100" "$work/releases" 2>/dev/null || return 1
    only=.
    case $1 in *-*) ;; *) only='^[0-9.]*$' ;; esac
    # «~» sorts before the end of a line: 0.1.0~alpha.5 is older than 0.1.0.
    newest=$(sed -n 's/.*"tag_name": *"server-v\([0-9][0-9A-Za-z.-]*\)".*/\1/p' "$work/releases" | grep -- "$only" | tr - '~' | sort -V | tail -n 1)
    [ "$(printf '%s\n%s\n' "$(printf %s "$1" | tr - '~')" "$newest" | sort -V | tail -n 1 | tr '~' -)" != "$1" ] || newest=
    version=$(printf %s "$newest" | tr '~' -)
}

# cosign, of a known checksum, beside this script.
night_cosign() {
    COSIGN=${KINOLUNE_COSIGN:-$NIGHT/cosign}
    [ -z "${KINOLUNE_COSIGN:-}" ] || return 0
    # shellcheck disable=SC2046 # two words
    set -- $(night_arch)
    echo "$2  $COSIGN" | sha256sum -c - >/dev/null 2>&1 && return 0
    rm -f "$COSIGN"
    if ! fetch "$COSIGN_URL-$1" "$COSIGN.new" 2>/dev/null || ! echo "$2  $COSIGN.new" | sha256sum -c - >/dev/null 2>&1; then
        rm -f "$COSIGN.new"
        return 1
    fi
    chmod 0755 "$COSIGN.new"
    mv -f "$COSIGN.new" "$COSIGN"
}

# $1: how (verify, verify-blob), the rest: what. Signed by our release?
signed() {
    how=$1
    shift
    TUF_ROOT=$NIGHT/tuf "$COSIGN" "$how" --certificate-oidc-issuer https://token.actions.githubusercontent.com \
        --certificate-identity-regexp "$SIGNER" "$@" 2>/dev/null
}

# The files in $work and, for Docker, the image $version: sets $digest.
night_signed() {
    digest=
    signed verify-blob --bundle "$work/SHA256SUMS.cosign.bundle" "$work/SHA256SUMS" >/dev/null || return 1
    (cd "$work" && grep ' install-server\.sh$' SHA256SUMS | sha256sum -c - >/dev/null 2>&1) || return 1
    [ "$mode" = docker ] || return 0
    digest=$(signed verify "$IMAGE_REPO:$version" | grep -o '"docker-manifest-digest":"sha256:[0-9a-f]*"' | head -n 1 | grep -o 'sha256:[0-9a-f]*') || return 1
    [ -n "$digest" ]
}

night_run() {
    [ "$(id -u)" -eq 0 ] || die "--night-run is for the timer" "--night-run — для таймера" "--night-run — для таймера"
    work=$(mktemp -d /var/tmp/kinolune-night.XXXXXX)
    night_server || { echo "no server here"; return 0; }
    if in_server_data "[ -e \"\$1/$NIGHT_OFF\" ]"; then
        echo "switched off in the app"
        return 0
    fi
    have=$(night_version)
    [ -n "$have" ] || { echo "not a release: left alone"; return 0; }
    version=
    night_newer "$have" || { night_says unreachable "$have" ""; echo "GitHub does not answer"; return 0; }
    [ -n "$version" ] || { night_says current "$have" ""; echo "$have is the newest"; return 0; }
    # One that did not start here is not tried every night.
    if grep -qxF -- "$version" "$NIGHT/failed" 2>/dev/null; then
        echo "$version did not start here: waiting for the next one"
        return 0
    fi

    echo "$have -> $version"
    base=https://github.com/$REPO/releases/download/server-v$version
    for f in SHA256SUMS SHA256SUMS.cosign.bundle install-server.sh; do
        fetch "$base/$f" "$work/$f" 2>/dev/null || { night_says unverified "$have" "$version"; echo "no $f in the release"; return 0; }
    done
    night_cosign || { night_says unreachable "$have" "$version"; echo "cosign cannot be downloaded"; return 0; }
    if ! night_signed; then
        night_says unverified "$have" "$version"
        echo "the signature does not verify: not installing"
        return 1
    fi
    # The long download comes first, the server works meanwhile.
    [ "$mode" != docker ] || [ -n "${KINOLUNE_RELEASES:-}" ] || $DOCKER pull -q "$IMAGE_REPO:$version" >/dev/null 2>&1 || {
        night_says unreachable "$have" "$version"
        echo "the image cannot be downloaded"
        return 0
    }

    rm -f "$NIGHT/did-not-start"
    left=${KINOLUNE_NIGHT_WAIT:-10800}
    until night_free; do
        [ "$left" -gt 0 ] || { night_says busy "$have" "$version"; echo "somebody uses the server all night"; return 0; }
        sleep "$((left < 600 ? left : 600))"
        left=$((left - 600))
    done

    # The installer of that release: it knows its server best.
    rc=0
    KINOLUNE_NIGHT=1 KINOLUNE_IMAGE_DIGEST=$digest KINOLUNE_SUMS=$work/SHA256SUMS sh "$work/install-server.sh" "--$mode" --version "$version" --yes --no-open --no-firewall || rc=$?
    case $rc in
    0)
        night_server || true
        night_says updated "$have" "$version"
        # The next night with the script of this release.
        cat "$work/install-server.sh" > "$NIGHT/install-server.sh.new"
        mv -f "$NIGHT/install-server.sh.new" "$NIGHT/install-server.sh"
        rm -f "$NIGHT/failed" ;;
    75) night_says busy "$have" "$version" ;;
    *)
        # Only what was installed and did not work is given up on.
        [ ! -e "$NIGHT/did-not-start" ] || echo "$version" >> "$NIGHT/failed"
        night_says failed "$have" "$version" ;;
    esac
    rm -f "$NIGHT/did-not-start"
    [ "$rc" = 0 ] || [ "$rc" = 75 ]
}

# ---------------------------------------------------------------- start

main() {
    trap on_exit EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    trap 'exit 141' PIPE
    # cloud-init and systemd start scripts without it.
    if [ -z "${HOME:-}" ]; then
        HOME=$(getent passwd "$(id -u)" 2>/dev/null | cut -d : -f 6) || HOME=
        HOME=${HOME:-/}
        export HOME
    fi
    parse_args "$@"
    version=${version#server-v}
    version=${version#v}
    case $port_wanted in
    *[!0-9]*) die "--port needs a number" "--port: нужно число" "--port: потрібне число" ;;
    esac
    choose_mode
    service_checks
    service_as_root "$@"
    lock
    if [ "$action" = uninstall ]; then service_uninstall; else service_install; fi
}

# Everything above only names things: a download that is cut short does
# nothing. Keep this the last line.
{ main "$@"; exit; }
