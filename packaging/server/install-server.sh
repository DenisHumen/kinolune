#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Kinolune server: install, update or remove with one command (SRV-020,
# SRV-026).
#
#   curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sh
#
# It says what it is going to do and asks before it starts. With Docker
# (Linux, macOS) it needs no administrator rights; without Docker it installs
# a system service (Debian, Ubuntu, Fedora, Arch and relatives with systemd,
# x86_64 or aarch64) and asks for your password through sudo.
#
# With Docker it
#   - downloads the server image and starts the container `kinolune-server`
#     (again after every reboot), with the fewest rights it can have;
#   - keeps its data in the volume kinolune-server-data and the key of its
#     secrets apart from them, in kinolune-server-keys;
#   - lets it read (never change) the usual places of films: /mnt, /media,
#     /srv, /volume*, your home folder; or only the folders of --media.
# As a system service it
#   - downloads the `alpha-media` binary of the latest server release (GitHub
#     Releases, tag server-v*) and checks it against SHA256SUMS and, when
#     `cosign` is installed, the keyless signature of SHA256SUMS; its FFmpeg
#     (LGPL) and other libraries go to /usr/local/lib/kinolune-server;
#   - creates the system user `kinolune-server` (in the group of your home
#     folder, so that it can read films there), the data directory
#     /var/lib/kinolune-server and the systemd service kinolune-server;
#   - keeps the key of the server's secrets in /etc/kinolune-server/secrets.key
#     (root, readable by the service only), outside the data.
# In both cases it opens the port for the home network only, if ufw or
# firewalld is active, waits until the server answers and prints the address
# of the page where the rest is done. Nothing is opened to the internet.
# Running it again updates the server and keeps the data. Options:
#
#   --media PATH       a folder with films; several times for several folders
#   --port N           port of the server, default 8487 or the next free one
#   --docker           install with Docker
#   --service          install as a system service, even if there is Docker
#   --version X.Y.Z    service: this server release instead of the latest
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
# to wait for the server, default 60).
set -eu

REPO=${KINOLUNE_REPO:-DenisHumen/kinolune}
SELF_URL=${KINOLUNE_INSTALLER_URL:-https://raw.githubusercontent.com/$REPO/main/packaging/server/install-server.sh}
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

case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in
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
        sed -n '4,/^set -eu$/p' "$0" | sed -e '/^set -eu$/d' -e 's/^# \{0,1\}//'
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
# In a function, so that "$@" stays intact for the sudo re-run below.
parse_args "$@"
version=${version#server-v}
version=${version#v}

case $port_wanted in
*[!0-9]*) die "--port needs a number" "--port: нужно число" "--port: потрібне число" ;;
esac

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

# Waits for the server on $port; its /health answer lands in $health.
wait_health() {
    health=
    i=0
    while [ $i -lt "${KINOLUNE_HEALTH_TIMEOUT:-60}" ]; do
        health=$(curl -fsk --max-time 3 "https://127.0.0.1:$port/health" 2>/dev/null) || health=
        if printf '%s' "$health" | grep -q '"status":"ok"'; then
            return 0
        fi
        i=$((i + 1))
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

# ---------------------------------------------------------------- Docker

DOCKER=docker
docker_exists() { command -v docker >/dev/null 2>&1 && docker container inspect "$1" >/dev/null 2>&1; }
label() { $DOCKER container inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null || true; }

# The socket is there, but nobody answers behind it.
docker_stopped() { command -v systemctl >/dev/null 2>&1 && ! systemctl -q is-active docker; }

docker_ready() {
    command -v docker >/dev/null 2>&1 || die "Docker is not installed: https://docs.docker.com/get-docker/" "Docker не установлен: https://docs.docker.com/get-docker/" "Docker не встановлено: https://docs.docker.com/get-docker/"
    why=$(docker info 2>&1 >/dev/null) && return 0
    case $why in
    *[Pp]ermission\ denied*)
        if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
            say "Your user may not use Docker directly: sudo may ask for your password." \
                "Вашему пользователю Docker напрямую недоступен: sudo может спросить пароль." \
                "Вашому користувачу Docker напряму недоступний: sudo може запитати пароль."
            sudo docker info >/dev/null 2>&1 && DOCKER='sudo docker' && return 0
        fi
        docker_stopped || die "your user may not use Docker. Run: sudo usermod -aG docker \$USER, sign out and in, and run this command again" \
            "вашему пользователю нельзя работать с Docker. Выполните: sudo usermod -aG docker \$USER, выйдите из системы, войдите и повторите команду" \
            "вашому користувачу не можна працювати з Docker. Виконайте: sudo usermod -aG docker \$USER, вийдіть із системи, увійдіть і повторіть команду"
        ;;
    esac
    if [ "$(uname -s)" = Darwin ]; then
        die "Docker is installed but not running. Start Docker Desktop, wait for \"Engine running\" and run this command again" \
            "Docker установлен, но не запущен. Откройте Docker Desktop, дождитесь «Engine running» и повторите команду" \
            "Docker встановлено, але не запущено. Відкрийте Docker Desktop, дочекайтеся «Engine running» і повторіть команду"
    fi
    die "Docker is installed but does not answer. Start it: sudo systemctl start docker, and run this command again" \
        "Docker установлен, но не отвечает. Запустите его: sudo systemctl start docker, и повторите команду" \
        "Docker встановлено, але не відповідає. Запустіть його: sudo systemctl start docker, і повторіть команду"
}

# A virtual machine runs the containers (Docker Desktop, Colima): the host
# network is the machine's, not this computer's.
docker_in_vm() {
    [ "${KINOLUNE_NETWORK:-}" != bridge ] || return 0
    [ "$(uname -s)" != Darwin ] || return 0
    $DOCKER info -f '{{.OperatingSystem}}' 2>/dev/null | grep -qi 'docker desktop'
}

usual_folders() {
    if [ "$(uname -s)" = Darwin ]; then
        set -- "$HOME" /Volumes
    else
        set -- /mnt /media /run/media /srv /volume[0-9]*
        [ "$(id -u)" -eq 0 ] || set -- "$@" "$HOME"
    fi
    for d in "$@"; do
        case $d in *[:,]*) continue ;; esac
        [ -d "$d" ] && printf '%s\n' "$d"
    done
    return 0
}

group_of() { stat -c %g "$1" 2>/dev/null || stat -f %g "$1"; }

docker_image() {
    if [ -n "${KINOLUNE_IMAGE:-}" ]; then
        image=$KINOLUNE_IMAGE
        $DOCKER pull -q "$image" >/dev/null 2>&1 || $DOCKER image inspect "$image" >/dev/null 2>&1 ||
            die "cannot download the image $image" "не удалось скачать образ $image" "не вдалося завантажити образ $image"
        return 0
    fi
    image=$IMAGE_REPO:latest
    # A release from before the web page: the newest build has it.
    if ! $DOCKER pull -q "$image" >/dev/null 2>&1 || [ "$($DOCKER image inspect -f '{{index .Config.Labels "app.kinolune.web-setup"}}' "$image" 2>/dev/null)" != 1 ]; then
        image=$IMAGE_REPO:edge
        $DOCKER pull -q "$image" >/dev/null || die "cannot download the server: check the internet connection and run this command again" \
            "не удалось скачать сервер: проверьте интернет и повторите команду" \
            "не вдалося завантажити сервер: перевірте інтернет і повторіть команду"
    fi
}

docker_main() {
    docker_ready
    FIREWALL_MARK=${XDG_CONFIG_HOME:-$HOME/.config}/$NAME/firewall-port
    if [ "$action" = uninstall ]; then docker_uninstall; return 0; fi
    old=
    if $DOCKER container inspect "$NAME" >/dev/null 2>&1; then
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
        say "Kinolune server will be installed with Docker:" "Сервер Kinolune будет установлен через Docker:" "Сервер Kinolune буде встановлено через Docker:"
        say "  - container $NAME, starts with the computer" "  - контейнер $NAME, запускается вместе с компьютером" "  - контейнер $NAME, запускається разом із комп’ютером"
        say "  - data in the Docker volumes $NAME-data and $NAME-keys" "  - данные в томах Docker $NAME-data и $NAME-keys" "  - дані в томах Docker $NAME-data і $NAME-keys"
        say "  - it can read, but not change, these folders:" "  - он может читать, но не менять эти папки:" "  - він може читати, але не змінювати ці теки:"
        printf '%s\n' "$media" | sed -e '/^$/d' -e 's/^/      /'
        say "    (only your own: add  --media /path/to/films)" "    (только свои: добавьте  --media /путь/к/фильмам)" "    (лише свої: додайте  --media /шлях/до/фільмів)"
        say "  - only your home network can connect" "  - подключиться можно только из домашней сети" "  - під’єднатися можна лише з домашньої мережі"
        say "  Remove later: the same command with  -s -- --uninstall  after sh" "  Удалить потом: та же команда с  -s -- --uninstall  после sh" "  Видалити потім: та сама команда з  -s -- --uninstall  після sh"
        confirm "Continue?" "Продолжить?" "Продовжити?" || exit 1
    fi
    step "Downloading the server" "Скачиваю сервер" "Завантажую сервер"
    docker_image

    # The container: no root, no capabilities, a read-only view of the media.
    set -- --restart unless-stopped --cap-drop ALL --security-opt no-new-privileges \
        --log-opt max-size=10m --log-opt max-file=3 \
        -v "$NAME-data:/var/lib/kinolune-server" -v "$NAME-keys:/var/lib/kinolune-keys" \
        -e ALPHA_MEDIA_SECRETS_KEY_FILE=/var/lib/kinolune-keys/secrets.key -e ALPHA_MEDIA_SECRETS_KEY_CREATE=on \
        -e "ALPHA_MEDIA_NAME=$(hostname 2>/dev/null | sed 's/\..*//')" \
        --label app.kinolune.installer=1 --label "app.kinolune.port=$port"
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
    [ "$(id -u)" -eq 0 ] || groups="$groups$(id -g) "
    [ "$(id -u)" -eq 0 ] || set -- "$@" --group-add "$(id -g)"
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

    if [ -n "$old" ]; then
        step "Updating" "Обновляю" "Оновлюю"
        $DOCKER rm -f "$NAME-previous" >/dev/null 2>&1 || true
        $DOCKER stop "$NAME" >/dev/null
        $DOCKER rename "$NAME" "$NAME-previous"
    else
        step "Starting" "Запускаю" "Запускаю"
    fi
    if ! $DOCKER run -d --name "$NAME" "$@" "$image" >/dev/null || ! wait_health; then
        $DOCKER logs --tail 30 "$NAME" >&2 || true
        $DOCKER rm -f "$NAME" >/dev/null 2>&1 || true
        if [ -n "$old" ]; then
            $DOCKER rename "$NAME-previous" "$NAME"
            $DOCKER start "$NAME" >/dev/null
            die "the new version did not start, the old one is back: see the log above" "новая версия не запустилась, вернул прежнюю: смотрите журнал выше" "нова версія не запустилася, повернув попередню: дивіться журнал вище"
        fi
        die "the server did not start: see the log above" "сервер не запустился: смотрите журнал выше" "сервер не запустився: дивіться журнал вище"
    fi
    $DOCKER rm "$NAME-previous" >/dev/null 2>&1 || true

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
}

# ---------------------------------------------------------------- which way

systemd_here() { [ "$(uname -s)" = Linux ] && [ -d /run/systemd/system ]; }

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
    elif [ "$(uname -s)" = Darwin ]; then
        die "Docker is not installed. Install Docker Desktop from https://www.docker.com/products/docker-desktop/, start it and run this command again" \
            "Docker не установлен. Поставьте Docker Desktop с https://www.docker.com/products/docker-desktop/, запустите его и повторите команду" \
            "Docker не встановлено. Встановіть Docker Desktop з https://www.docker.com/products/docker-desktop/, запустіть його та повторіть команду"
    else
        die "this system has neither Docker nor systemd. Install Docker (https://docs.docker.com/engine/install/) and run this command again" \
            "в этой системе нет ни Docker, ни systemd. Поставьте Docker (https://docs.docker.com/engine/install/) и повторите команду" \
            "у цій системі немає ні Docker, ні systemd. Встановіть Docker (https://docs.docker.com/engine/install/) і повторіть команду"
    fi
fi
if [ "$mode" = docker ]; then
    docker_main
    exit 0
fi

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

if [ "$(id -u)" -ne 0 ]; then
    command -v sudo >/dev/null 2>&1 || die "run as root: curl -fsSL <url> | sudo sh" \
        "запустите от root: curl -fsSL <адрес> | sudo sh" \
        "запустіть від root: curl -fsSL <адреса> | sudo sh"
    service_plan
    say "The system service needs administrator rights: sudo may ask for your password." \
        "Для системной службы нужны права администратора: sudo может спросить ваш пароль." \
        "Для системної служби потрібні права адміністратора: sudo може запитати ваш пароль."
    if [ -f "$0" ]; then
        exec sudo -- sh "$0" --service --planned "$@"
    fi
    # Read from a pipe: the same script once more, as a file for sudo.
    self=$(mktemp)
    trap 'rm -f "$self"' EXIT INT TERM
    curl -fsSL "$SELF_URL" -o "$self"
    sudo -- sh "$self" --service --planned "$@"
    exit 0
fi
service_plan

# ---------------------------------------------------------------- checks

[ "$(uname -s)" = Linux ] || die "this installer is for Linux; on Windows and macOS see packaging/server/README.md" \
    "этот установщик — для Linux; для Windows и macOS см. packaging/server/README.md" \
    "цей інсталятор — для Linux; для Windows і macOS див. packaging/server/README.md"
[ -d /run/systemd/system ] || die "systemd is not running here; use Docker instead: docker compose up -d (packaging/server/docker/compose.yaml)" \
    "systemd здесь не запущен; используйте Docker: docker compose up -d (packaging/server/docker/compose.yaml)" \
    "systemd тут не запущено; скористайтеся Docker: docker compose up -d (packaging/server/docker/compose.yaml)"

case $(uname -m) in
x86_64 | amd64) arch=x86_64 ;;
aarch64 | arm64) arch=aarch64 ;;
*) die "unsupported CPU $(uname -m): x86_64 and aarch64 only" "процессор $(uname -m) не поддерживается: только x86_64 и aarch64" "процесор $(uname -m) не підтримується: лише x86_64 та aarch64" ;;
esac
target=$arch-unknown-linux-musl

distro=unknown
if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    ids=$(. /etc/os-release && echo "${ID:-} ${ID_LIKE:-}")
    for id in $ids; do
        case $id in
        debian | ubuntu) distro=debian; break ;;
        fedora | rhel | centos) distro=fedora; break ;;
        arch | archarm) distro=arch; break ;;
        esac
    done
fi

# ---------------------------------------------------------------- helpers

pkg_install() {
    case $distro in
    debian)
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@" >/dev/null
        ;;
    fedora) dnf install -y -q "$@" >/dev/null ;;
    arch) pacman -Sy --needed --noconfirm "$@" >/dev/null ;;
    *) return 1 ;;
    esac
}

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

if [ $action = uninstall ]; then
    if [ -n "$purge" ] && [ -z "$yes" ]; then
        if [ -r /dev/tty ]; then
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
    systemctl disable --now "$SERVICE" >/dev/null 2>&1 || true
    firewall_close
    rm -f "$UNIT" "$BIN" "$STAMP"
    rm -rf "$BUNDLE"
    rm -rf "/etc/systemd/system/$SERVICE.service.d"
    systemctl daemon-reload
    systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
    if [ -n "$purge" ]; then
        rm -rf "$DATA_DIR" "$CONF_DIR" "$SYSUSERS"
        userdel "$SVC_USER" >/dev/null 2>&1 || true
        say "Removed, together with all data." "Удалено вместе со всеми данными." "Видалено разом з усіма даними."
    else
        say "Removed. Your library and settings stay in $DATA_DIR and $CONF_DIR;" \
            "Удалено. Медиатека и настройки остались в $DATA_DIR и $CONF_DIR;" \
            "Видалено. Медіатека й налаштування лишилися в $DATA_DIR і $CONF_DIR;"
        say "install again to get them back, or run with --uninstall --purge to delete them." \
            "установите снова, чтобы вернуть их, или запустите с --uninstall --purge, чтобы удалить." \
            "встановіть знову, щоб повернути їх, або запустіть з --uninstall --purge, щоб видалити."
    fi
    exit 0
fi

# ---------------------------------------------------------------- install

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM

deps
if [ -n "$from_file" ]; then
    get_from_file
elif [ -n "$from_image" ]; then
    get_from_image
else
    get_from_release
fi
unit_files
chmod 0755 "$work/pkg/alpha-media"
# The program finds its libraries at their final place only: they go there
# first, and the old ones come back if it does not run.
if [ -f "$work/pkg/bundle/lib/ld-musl.so.1" ]; then
    rm -rf "$BUNDLE.new" "$BUNDLE.old"
    mkdir -p "${BUNDLE%/*}"
    cp -R "$work/pkg/bundle" "$BUNDLE.new"
    chown -R root:root "$BUNDLE.new"
    chmod -R u=rwX,go=rX "$BUNDLE.new"
    [ ! -e "$BUNDLE" ] || mv "$BUNDLE" "$BUNDLE.old"
    mv "$BUNDLE.new" "$BUNDLE"
    command -v restorecon >/dev/null 2>&1 && restorecon -R "$BUNDLE" 2>/dev/null || true
fi
new_version=$("$work/pkg/alpha-media" --version 2>/dev/null) || new_version=
new_version=${new_version##* }
if [ -z "$new_version" ]; then
    [ ! -d "$work/pkg/bundle" ] || rm -rf "$BUNDLE"
    [ ! -e "$BUNDLE.old" ] || mv "$BUNDLE.old" "$BUNDLE"
    die "the downloaded binary does not run on this machine" "скачанный бинарник не запускается на этой машине" "завантажений бінарник не запускається на цій машині"
fi
rm -rf "$BUNDLE.old"

old_version=
[ -x "$BIN" ] && old_version=$("$BIN" --version 2>/dev/null | sed 's/.* //' || true)

step "Creating the user $SVC_USER and $DATA_DIR" "Создаю пользователя $SVC_USER и $DATA_DIR" "Створюю користувача $SVC_USER і $DATA_DIR"
install -D -m 0644 "$work/pkg/kinolune-server.sysusers" "$SYSUSERS"
if command -v systemd-sysusers >/dev/null 2>&1; then
    systemd-sysusers "$SYSUSERS"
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

# A new server on a taken port moves to the next free one; --port changes it.
if [ -z "$old_version" ] || [ -n "$port_wanted" ]; then
    port=$(listen_port)
    if [ -z "$old_version" ] && [ "$port" = "$PORT" ] || [ -n "$port_wanted" ] && [ "$port_wanted" != "$port" ]; then
        pick_port
        if [ "$port" != "$(listen_port)" ]; then
            sed '/^ALPHA_MEDIA_LISTEN=/d' "$ENV_FILE" > "$ENV_FILE.new"
            echo "ALPHA_MEDIA_LISTEN=0.0.0.0:$port" >> "$ENV_FILE.new"
            cat "$ENV_FILE.new" > "$ENV_FILE"
            rm -f "$ENV_FILE.new"
        fi
    fi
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
if [ -n "$old_version" ]; then
    systemctl restart "$SERVICE"
else
    systemctl start "$SERVICE"
fi
port=$(listen_port)
firewall_open

step "Waiting for the server to answer" "Жду, пока сервер ответит" "Чекаю, поки сервер відповість"
if ! wait_health; then
    journalctl -u "$SERVICE" --no-pager -n 30 >&2 || true
    die "the server did not start: see the log above (journalctl -u $SERVICE)" \
        "сервер не запустился: смотрите журнал выше (journalctl -u $SERVICE)" \
        "сервер не запустився: дивіться журнал вище (journalctl -u $SERVICE)"
fi

echo
if [ -n "$old_version" ] && [ "$old_version" != "$new_version" ]; then
    say "Kinolune server updated: $old_version -> $new_version." "Сервер Kinolune обновлён: $old_version -> $new_version." "Сервер Kinolune оновлено: $old_version -> $new_version."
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
