#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Kinolune server: install, update or remove with one command (SRV-020).
#
#   curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh
#
# Debian, Ubuntu, Fedora, Arch (and their relatives) with systemd, x86_64 or
# aarch64. What it does:
#   - installs the dependencies it needs (curl, CA certificates, tar);
#   - downloads the static `alpha-media` binary of the latest server release
#     (GitHub Releases, tag server-v*), checks it against SHA256SUMS and, when
#     `cosign` is installed, the keyless signature of SHA256SUMS;
#   - creates the system user `kinolune-server`, the data directory
#     /var/lib/kinolune-server and the systemd service kinolune-server
#     (started now and on every boot);
#   - keeps the key of the server's secrets (token signing key, family keys)
#     in /etc/kinolune-server/secrets.key, readable by root only and handed
#     to the service by systemd, so a copy of the data alone opens nothing;
#   - opens port 8487/tcp and mDNS (5353/udp) for the home network only, if
#     firewalld or ufw is active (the server itself also refuses the internet);
#   - prints the address and waits until the server answers.
# Running it again updates the server and keeps the data. Options:
#
#   --version X.Y.Z    install this server release instead of the latest
#   --from-file PATH   install from a downloaded kinolune-server-*.tar.gz
#                      (or a bare alpha-media binary) instead of downloading
#   --from-image REF   take the binary from a Docker image (e.g. :edge)
#   --with-vaapi       also install VA-API drivers (Intel/AMD hardware video)
#   --no-firewall      do not touch firewalld/ufw
#   --uninstall        remove the server; keeps data, settings and the user
#   --purge            with --uninstall: also delete data, settings and user
#   -y, --yes          do not ask (needed for --purge without a terminal)
#   -h, --help         this help
#
# Environment: KINOLUNE_REPO (owner/name, default DenisHumen/kinolune),
# KINOLUNE_HEALTH_TIMEOUT (seconds to wait for the server, default 60).
set -eu

REPO=${KINOLUNE_REPO:-DenisHumen/kinolune}
SERVICE=kinolune-server
SVC_USER=kinolune-server
BIN=/usr/local/bin/alpha-media
UNIT=/etc/systemd/system/$SERVICE.service
SYSUSERS=/etc/sysusers.d/$SERVICE.conf
CONF_DIR=/etc/$SERVICE
ENV_FILE=$CONF_DIR/env
DATA_DIR=/var/lib/$SERVICE
STAMP=$CONF_DIR/installed-by
# Key of the server's secrets file (token signing key, family keys), kept
# out of $DATA_DIR so a copy of the data alone opens nothing (BUG-044). Only
# root reads it; systemd hands it to the service (LoadCredential=).
SECRETS_KEY=$CONF_DIR/secrets.key
SECRETS_DROPIN=/etc/systemd/system/$SERVICE.service.d/secrets-key.conf
PORT=8487
# Home-network ranges, the same as the server's own filter (server/src/net.rs).
LAN4="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16"
LAN6="fc00::/7 fe80::/10"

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
        sed -n '4,36p' "$0" | sed 's/^# \{0,1\}//'
    else
        echo "Options: --version X.Y.Z, --from-file PATH, --from-image REF, --with-vaapi, --no-firewall, --uninstall [--purge] [--yes]."
        echo "Details: https://github.com/$REPO/blob/main/packaging/server/install-server.sh"
    fi
}

# ---------------------------------------------------------------- arguments

parse_args() {
while [ $# -gt 0 ]; do
    case $1 in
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

if [ "$(id -u)" -ne 0 ]; then
    if [ -f "$0" ] && command -v sudo >/dev/null 2>&1; then
        exec sudo -- sh "$0" "$@"
    fi
    die "run as root: curl -fsSL <url> | sudo sh" \
        "запустите от root: curl -fsSL <адрес> | sudo sh" \
        "запустіть від root: curl -fsSL <адреса> | sudo sh"
fi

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

lan_address() {
    a=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1)
    [ -n "$a" ] || a=$(hostname -I 2>/dev/null | cut -d ' ' -f 1)
    echo "${a:-127.0.0.1}"
}

# ---------------------------------------------------------------- firewall

firewall_open() {
    [ -n "$firewall" ] || return 0
    port=$(listen_port)
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        step "firewalld: opening $port/tcp and mDNS for the home network only" \
            "firewalld: открываю $port/tcp и mDNS только для домашней сети" \
            "firewalld: відкриваю $port/tcp і mDNS лише для домашньої мережі"
        for net in $LAN4 $LAN6; do
            fam=ipv4; case $net in *:*) fam=ipv6 ;; esac
            for pp in "$port/tcp" 5353/udp; do
                rule="rule family=$fam source address=$net port port=${pp%/*} protocol=${pp#*/} accept"
                firewall-cmd -q --permanent --add-rich-rule="$rule" 2>/dev/null || true
            done
        done
        firewall-cmd -q --reload
        echo "$port" > "$CONF_DIR/firewall-port"
    elif command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
        step "ufw: opening $port/tcp and mDNS for the home network only" \
            "ufw: открываю $port/tcp и mDNS только для домашней сети" \
            "ufw: відкриваю $port/tcp і mDNS лише для домашньої мережі"
        for net in $LAN4 $LAN6; do
            ufw allow from "$net" to any port "$port" proto tcp comment "$SERVICE" >/dev/null
            ufw allow from "$net" to any port 5353 proto udp comment "$SERVICE" >/dev/null
        done
        echo "$port" > "$CONF_DIR/firewall-port"
    fi
}

firewall_close() {
    [ -n "$firewall" ] || return 0
    [ -r "$CONF_DIR/firewall-port" ] || return 0
    port=$(cat "$CONF_DIR/firewall-port")
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        for net in $LAN4 $LAN6; do
            fam=ipv4; case $net in *:*) fam=ipv6 ;; esac
            for pp in "$port/tcp" 5353/udp; do
                rule="rule family=$fam source address=$net port port=${pp%/*} protocol=${pp#*/} accept"
                firewall-cmd -q --permanent --remove-rich-rule="$rule" 2>/dev/null || true
            done
        done
        firewall-cmd -q --reload || true
    elif command -v ufw >/dev/null 2>&1; then
        for net in $LAN4 $LAN6; do
            ufw delete allow from "$net" to any port "$port" proto tcp >/dev/null 2>&1 || true
            ufw delete allow from "$net" to any port 5353 proto udp >/dev/null 2>&1 || true
        done
    fi
    rm -f "$CONF_DIR/firewall-port"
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
new_version=$("$work/pkg/alpha-media" --version 2>/dev/null | sed 's/.* //') ||
    die "the downloaded binary does not run on this machine" "скачанный бинарник не запускается на этой машине" "завантажений бінарник не запускається на цій машині"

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

# The secrets key: made once, never replaced (the server cannot open its
# secrets without it); the server moves an older data directory to it.
if [ ! -s "$SECRETS_KEY" ]; then
    (umask 077 && od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$SECRETS_KEY.new" && echo >> "$SECRETS_KEY.new")
    chown root:root "$SECRETS_KEY.new"
    chmod 0600 "$SECRETS_KEY.new"
    mv -f "$SECRETS_KEY.new" "$SECRETS_KEY"
fi
install -d -m 0755 "${SECRETS_DROPIN%/*}"
cat > "$SECRETS_DROPIN" <<DROPIN
# Written by install-server.sh (BUG-044): the key of the secrets file lives
# outside $DATA_DIR. Back it up apart from the data: without it the server
# cannot open its keys and devices must be paired again.
[Service]
LoadCredential=secrets-key:$SECRETS_KEY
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
firewall_open

port=$(listen_port)
step "Waiting for the server to answer" "Жду, пока сервер ответит" "Чекаю, поки сервер відповість"
ok=
health=
i=0
while [ $i -lt "${KINOLUNE_HEALTH_TIMEOUT:-60}" ]; do
    health=$(curl -fsk --max-time 3 "https://127.0.0.1:$port/health" 2>/dev/null) || health=
    if printf '%s' "$health" | grep -q '"status":"ok"'; then
        ok=1
        break
    fi
    i=$((i + 1))
    sleep 1
done
if [ -z "$ok" ]; then
    journalctl -u "$SERVICE" --no-pager -n 30 >&2 || true
    die "the server did not start: see the log above (journalctl -u $SERVICE)" \
        "сервер не запустился: смотрите журнал выше (journalctl -u $SERVICE)" \
        "сервер не запустився: дивіться журнал вище (journalctl -u $SERVICE)"
fi

addr=$(lan_address)
echo
if [ -n "$old_version" ] && [ "$old_version" != "$new_version" ]; then
    say "Kinolune server updated: $old_version -> $new_version." "Сервер Kinolune обновлён: $old_version -> $new_version." "Сервер Kinolune оновлено: $old_version -> $new_version."
elif [ -n "$old_version" ]; then
    say "Kinolune server $new_version reinstalled (already up to date)." "Сервер Kinolune $new_version переустановлен (уже последняя версия)." "Сервер Kinolune $new_version перевстановлено (вже остання версія)."
else
    say "Kinolune server $new_version is installed and running." "Сервер Kinolune $new_version установлен и работает." "Сервер Kinolune $new_version встановлено, він працює."
fi
say "  Address:  https://$addr:$port  (home network only)" "  Адрес:    https://$addr:$port  (только домашняя сеть)" "  Адреса:   https://$addr:$port  (лише домашня мережа)"
say "  Data:     $DATA_DIR" "  Данные:   $DATA_DIR" "  Дані:     $DATA_DIR"
say "  Key:      $SECRETS_KEY  (back it up apart from the data)" \
    "  Ключ:     $SECRETS_KEY  (храните копию отдельно от данных)" \
    "  Ключ:     $SECRETS_KEY  (зберігайте копію окремо від даних)"
say "  Log:      journalctl -u $SERVICE -f" "  Журнал:   journalctl -u $SERVICE -f" "  Журнал:   journalctl -u $SERVICE -f"
say "  Media:    give the server read access, e.g. sudo setfacl -R -m u:$SVC_USER:rX /srv/media" \
    "  Медиа:    дайте серверу доступ на чтение, например sudo setfacl -R -m u:$SVC_USER:rX /srv/media" \
    "  Медіа:    дайте серверу доступ на читання, наприклад sudo setfacl -R -m u:$SVC_USER:rX /srv/media"
# No owner yet (/health "setup_required": true, SRV-021): the app asks for
# the one-time setup code when it claims the server (ADR-0162, ADR-0188).
# Printed on every run until somebody claims the server.
if printf '%s' "$health" | grep -q '"setup_required":true'; then
    code_file=$DATA_DIR/setup-code.txt
    code=
    [ -r "$code_file" ] && code=$(tr -d '[:space:]' < "$code_file")
    echo
    if [ -n "$code" ]; then
        say "  Setup code: $code" "  Код настройки: $code" "  Код налаштування: $code"
    else
        say "  Setup code: sudo cat $code_file" "  Код настройки: sudo cat $code_file" "  Код налаштування: sudo cat $code_file"
    fi
    say "  The app asks for it when you add this server; the first account becomes the owner." \
        "  Приложение спросит его при добавлении сервера; первая учётная запись станет владельцем." \
        "  Застосунок спитає його під час додавання сервера; перший обліковий запис стане власником."
    say "  To show it again: sudo cat $code_file" \
        "  Показать снова: sudo cat $code_file" \
        "  Показати знову: sudo cat $code_file"
fi
echo
say "Open Kinolune on your phone or TV: the server will be found automatically." \
    "Откройте Kinolune на телефоне или ТВ — сервер найдётся сам." \
    "Відкрийте Kinolune на телефоні або ТБ — сервер знайдеться сам."
