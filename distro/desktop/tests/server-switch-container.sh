#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The server inside Kinolune OS Desktop (DIST-062), off, on and off again, under
# a real systemd with the units, presets and programs of the image:
#   - off: no process, no port, no hole in the firewall;
#   - on: the web control, the media server and the shares answer, a folder of a
#     person's home is a library, nothing else of the home is in reach;
#   - off again: the same as before the first time;
#   - a power cut halfway is finished at the next start;
#   - what cannot start leaves nothing behind.
#
#   distro/desktop/tests/server-switch-container.sh <alpha-media> <kinolune-server-switch>
#   IMAGE=<built Desktop image> distro/desktop/tests/server-switch-container.sh
#
# The first form puts the server's part of the image together on the same base in
# a few minutes, without Plasma. No SELinux and no password window of Plasma here
# (that is vm-desktop.sh). ENGINE=docker|podman, NAME, BASE, KEEP=1.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-server-switch-test}"
BASE="${BASE:-ghcr.io/denishumen/fedora-bootc:45}"
made=""
cleanup() {
    [[ "${KEEP:-0}" == 1 ]] && return 0
    "${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
    [[ -z "${made}" ]] || "${ENGINE}" rmi "${made}" >/dev/null 2>&1 || true
}
trap cleanup EXIT
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true

if [[ -z "${IMAGE:-}" ]]; then
    MEDIA="${1:?usage: server-switch-container.sh <alpha-media> <kinolune-server-switch>}"
    SWITCH="${2:?usage: server-switch-container.sh <alpha-media> <kinolune-server-switch>}"
    log "Building the computer"
    made="${NAME}"
    W="$(mktemp -d)"
    cp -a "${DISTRO_DIR}/admin" "${DISTRO_DIR}/i18n" "${DISTRO_DIR}/rootfs" "${W}/"
    cp -a "${DISTRO_DIR}/desktop" "${W}/desktop"
    cp "${MEDIA}" "${W}/alpha-media"
    cp "${SWITCH}" "${W}/kinolune-server-switch"
    cat > "${W}/Containerfile" <<EOD
FROM ${BASE} AS build
RUN dnf install -y -q --setopt=install_weak_deps=False golang gcc pam-devel >/dev/null
COPY admin /src/admin
COPY i18n /src/i18n
RUN cd /src/admin && mkdir /out && export GOCACHE=/tmp/c GOPATH=/tmp/g \
 && CGO_ENABLED=0 go build -o /out/ ./cmd/alpha-admin ./cmd/alpha-admin-files ./cmd/alpha-notify \
 && CGO_ENABLED=1 go build -tags pam -o /out/ ./cmd/alpha-admin-auth ./cmd/alpha-admin-priv
FROM ${BASE}
COPY desktop/server-packages.txt /tmp/list
RUN dnf install -y -q --setopt=install_weak_deps=False firewalld iproute python3 avahi \
        \$(grep -Ev '^(#|\$|intel-|zimg|libva|libvpl)' /tmp/list) >/dev/null && dnf clean all >/dev/null
COPY rootfs/ /in/
COPY desktop/shared-files.txt /tmp/shared
RUN cd /in && grep -Ev '^(#|\$)' /tmp/shared | while read -r f; do cp -a --parents "\$f" / || exit 1; done; rm -rf /in
COPY desktop/rootfs/ /
COPY --from=build /out/ /usr/libexec/alpha/
COPY --chmod=0755 alpha-media /usr/libexec/alpha/alpha-media
COPY --chmod=0755 kinolune-server-switch /usr/libexec/kinolune/kinolune-server-switch
RUN chmod 0755 /usr/libexec/alpha/* /usr/libexec/kinolune/* && chmod -R go-w /etc/samba \
 && sed -i 's/^VARIANT_ID=.*/VARIANT_ID=desktop/; \$a VARIANT_ID=desktop' /usr/lib/os-release \
 && firewall-offline-cmd --set-default-zone=home >/dev/null \
 && for s in samba-client ssh; do firewall-offline-cmd --zone=home --remove-service-from-zone=\$s; done >/dev/null \
 && systemctl preset firewalld.service sshd.service && cd /usr/lib/systemd/system \
 && systemctl preset \$(ls -d \$(sed -n 's/^[a-z]*able //p' ../system-preset/41-kinolune-server.preset) 2>/dev/null | grep -v @) \
 && systemctl set-default multi-user.target
CMD ["/usr/lib/systemd/systemd"]
EOD
    "${ENGINE}" build -q -t "${made}" -f "${W}/Containerfile" "${W}" >/dev/null
    rm -rf "${W:?}"
    IMAGE="${made}"
fi

log "Starting it"
# Without the screen: the app of TV mode has ports of its own, and they are not the server's.
"${ENGINE}" run -d --name "${NAME}" --network none --privileged --cgroupns=private --stop-signal SIGRTMIN+3 \
    --tmpfs /run --tmpfs /tmp -v /var/srv -v /var/home "${IMAGE}" /usr/lib/systemd/systemd --unit=multi-user.target >/dev/null

# A part of the test; each is a shell of its own in the computer.
part() {
    "${ENGINE}" exec -i "${NAME}" bash -c "$(cat <<'EOS'
set -Eeuo pipefail
trap 'echo "FAIL: line $LINENO: $BASH_COMMAND" >&2' ERR
S=/usr/libexec/kinolune/kinolune-server-switch
fail() { echo "FAIL: $*"; systemctl --failed --no-pager; journalctl -u 'alpha-*' -u 'kinolune-server*' -u smb --no-pager -n 60; exit 1; }
ok() { echo "OK $*"; }
booted() {
    for _ in $(seq 180); do
        case "$(systemctl is-system-running 2>/dev/null || true)" in running | degraded) return ;; esac
        sleep 0.5
    done
    fail "the computer did not start: $(systemctl list-jobs --no-pager)"
}
state() { "$S" status | python3 -Ic 'import json,sys; print(json.load(sys.stdin)["state"])'; }
until_state() { for _ in $(seq 120); do [[ "$(state)" == "$1" ]] && return; sleep 0.5; done; fail "state $(state), not $1"; }
# What a computer without the server has: ports, firewall, processes.
ports() { ss -Hltun | awk '{print $1, $5}' | sort -u; }
wall() { firewall-cmd --list-all; firewall-cmd --permanent --list-all; }
ours() { ps -eo comm= | grep -E '^(alpha-(admin|media|notify)|smbd|nmbd|wsdd|samba|winbindd|smartd|mdadm|kinolune-serv|systemd-inhibi)' | sort -u | tr '\n' ' ' || true; }
nothing() {
    [[ "$(state)" == off ]] || fail "state: $(state)"
    [[ -z "$(ours)" ]] || fail "still running: $(ours)"
    diff <(ports) /var/lib/before-ports || fail "a port is open"
    diff <(wall) /var/lib/before-wall || fail "the firewall is open"
    [[ -z "$(ls -A /var/srv/media)" ]] || fail "left in Media: $(ls -A /var/srv/media)"
    ! grep -q ' /var/srv/media/' /proc/self/mountinfo || fail "a folder is still mounted"
    [[ "$(systemctl is-enabled kinolune-server.target)" == disabled ]] || fail "on again after a restart"
    [[ ! -e /var/lib/kinolune-server/pending ]] || fail "something is unfinished"
    [[ -z "$(systemctl list-units --failed --no-legend 'alpha-*' 'kinolune-server*' 'smb*')" ]] || fail "failed units"
}
why() { local out; out="$("$@" 2>/dev/null || true)"; python3 -Ic 'import json,sys; print(json.loads(sys.argv[1].splitlines()[-1])["error"])' "$out"; }
c() { curl -sk --max-time 20 "$@"; }
EOS
)
$(cat)"
}

part <<'EOS'
booted
mount --make-rshared /
ports > /var/lib/before-ports
wall > /var/lib/before-wall
ports
nothing
for u in $(systemctl show -p Wants --value kinolune-server.target); do
    systemctl cat "$u" >/dev/null 2>&1 || fail "the target wants $u, and there is none"
    [[ "$u" == modprobe@* ]] || ! systemctl is-active -q "$u" || fail "$u runs in a computer whose server is off"
done
# A program that Server got and shared-files.txt did not (alpha-updated is not built for this test).
for p in $(cat /etc/samba/smb.conf.d/*.conf /usr/lib/systemd/system/*.{service,socket} | grep -v '^ *#' | grep -oE '/usr/libexec/(alpha|kinolune)/[A-Za-z0-9._-]+' | sort -u); do
    [[ -x "$p" || "$p" == */alpha-updated ]] || fail "$p is named by a file of the image and is not in it"
done
ok "off: no process, no port, no hole in the firewall"

for u in anna boris; do useradd -m "$u"; echo "$u:Pass-of-$u-1" | chpasswd; chmod 0700 "/var/home/$u"; done
[[ "$(why "$S" on)" == no_admin ]] || fail "on without an administrator"
usermod -aG wheel anna
runuser -u anna -- mkdir -p -m 0700 /var/home/anna/Видео
runuser -u anna -- sh -c 'umask 022; mkdir "/var/home/anna/Видео/Stalker (1979)" /var/home/anna/.secret; head -c 3M /dev/urandom > "/var/home/anna/Видео/Stalker (1979)/Stalker.1979.mkv"; echo mine > /var/home/anna/private.txt'
[[ "$(why runuser -u anna -- "$S" on)" == not_allowed ]] || fail "anna turned it on without rights"
[[ "$(runuser -u anna -- "$S" status | grep -c '"state":"off"')" == 1 ]] || fail "anna cannot see the state"
runuser -u anna -- pkexec "$S" on </dev/null >/dev/null 2>&1 && fail "pkexec without a password"
pkaction --verbose --action-id org.kinolune.server.switch | grep -q 'implicit active: *auth_admin_keep' || fail "the rule of polkit"
export PKEXEC_UID="$(id -u anna)"
[[ "$(why "$S" on --video /var/home/boris)" == folder_not_yours ]] || fail "the home of another person"
[[ "$(why "$S" on --video /var/home/anna)" == folder_not_yours ]] || fail "a whole home"
[[ "$(why "$S" on --video /var/home/anna/.secret)" == folder_hidden ]] || fail "a hidden folder"
systemd-run -q --unit=web python3 -m http.server 80 && sleep 2
[[ "$(why "$S" on)" == port_busy ]] || fail "on over another web server"
systemctl stop web
nothing
ok "refused with a reason, and nothing was changed"
EOS

part <<'EOS'
export PKEXEC_UID="$(id -u anna)"
time "$S" on --video /var/home/anna/Видео || fail "did not turn on"
[[ "$(state)" == on ]] || fail "state: $(state)"
[[ "$(systemctl is-enabled kinolune-server.target)" == enabled ]] || fail "off again after a restart"
for p in 80 443 445 8487; do ports | grep -q ":$p\$" || fail "nothing at $p"; done
for w in "$(firewall-cmd --list-all)" "$(firewall-cmd --permanent --list-all)"; do
    for x in http https ws-discovery 445/tcp 8487/tcp; do grep -qw -- "$x" <<< "$w" || fail "the firewall does not let $x in"; done
    ! grep -qwE 'ssh|cockpit|samba' <<< "$w" || fail "the firewall lets more in: $w"
done
systemd-inhibit --list --no-legend 2>/dev/null | grep -q 'Kinolune.*sleep.*block' || fail "the computer may fall asleep"
ok "on: ports, firewall, no sleep"

# The browser of this computer, without a certificate warning.
[[ "$(c -o /dev/null -w '%{http_code}' http://localhost/)" == 200 ]] || fail "http://localhost"
[[ "$(c -o /dev/null -w '%{http_code}' -H 'Host: evil.example' http://127.0.0.1/)" == 301 ]] || fail "another name at 127.0.0.1"
[[ "$(c http://localhost/api/v1/info | grep -c '"edition": *"desktop"')" == 1 ]] || fail "the edition: $(c http://localhost/api/v1/info)"
c -c /tmp/jar -H 'Origin: http://localhost' -H 'Content-Type: application/json' -d '{"username":"anna","password":"Pass-of-anna-1"}' http://localhost/api/v1/session > /tmp/body
csrf="$(python3 -Ic 'import json; print(json.load(open("/tmp/body"))["csrf_token"])')" || fail "sign-in: $(cat /tmp/body)"
# curl does not send a Secure cookie over http, browsers do so for localhost: https here.
get() { c -b /tmp/jar "https://localhost$1"; }
for _ in $(seq 60); do get /api/v1/media/libraries/status > /tmp/body; grep -q Видео /tmp/body && break; sleep 0.5; done
grep -q '"path": *"/var/srv/media/Видео"' /tmp/body || fail "no library of the folder: $(cat /tmp/body)"
for _ in $(seq 60); do c -b /tmp/jar 'https://localhost/api/v1/media/items?limit=5' > /tmp/body; grep -q Stalker /tmp/body && break; sleep 1; done
grep -q Stalker /tmp/body || fail "the film was not found: $(cat /tmp/body)"
ok "the folder of a person is a library with its film"

[[ "$(stat -c %a /var/home/anna)" == 700 ]] || fail "the home was opened"
[[ "$(ls /var/srv/media)" == Видео ]] || fail "in Media: $(ls /var/srv/media)"
grep ' /var/srv/media/' /proc/self/mountinfo | grep -q 'nosuid,nodev,noexec' || fail "programs can be run from the folder"
media="$(systemctl show -p MainPID --value alpha-media)"
nsenter -t "$media" -m -S "$(stat -c %u /proc/$media)" -G "$(stat -c %g /proc/$media)" cat /var/home/anna/private.txt 2>/dev/null && fail "the media server reads the home"
c -b /tmp/jar https://localhost/api/v1/services | grep -q not-found && fail "services that are not here are listed"
[[ "$(c -o /tmp/body -w '%{http_code}' -b /tmp/jar -H "X-CSRF-Token: $csrf" -H 'Origin: https://localhost' -H 'Content-Type: application/json' -d '{"name":"x"}' https://localhost/api/v1/reset)" == 404 ]] || fail "reset: $(cat /tmp/body)"
ok "nothing else of the home is in reach, no reset"

"$S" awake no
for _ in $(seq 20); do systemd-inhibit --list --no-legend 2>/dev/null | grep -q Kinolune || break; sleep 0.5; done
systemd-inhibit --list --no-legend 2>/dev/null | grep -q Kinolune && fail "still kept awake"
"$S" awake yes
ok "running: $(ours)"
echo "   memory: $(ps -eo rss=,comm= | awk '$2 ~ /^(alpha-|smbd|wsdd|smartd|kinolune-serv)/ {s += $1} END {printf "%d MB", s / 1024}')"
EOS

part <<'EOS'
# The web control turns SSH on; with the server off there is no page to close it.
c -c /tmp/jar -H 'Content-Type: application/json' -d '{"username":"anna","password":"Pass-of-anna-1"}' https://localhost/api/v1/session > /tmp/body
csrf="$(python3 -Ic 'import json; print(json.load(open("/tmp/body"))["csrf_token"])')"
c -X PUT -b /tmp/jar -H "X-CSRF-Token: $csrf" -H 'Content-Type: application/json' -d '{"enabled":true}' https://localhost/api/v1/ssh > /tmp/body
ports | grep -q ':22$' && firewall-cmd --list-services | grep -qw ssh || fail "SSH from the web control: $(cat /tmp/body)"
time "$S" off || fail "did not turn off"
nothing
[[ -s "/var/home/anna/Видео/Stalker (1979)/Stalker.1979.mkv" ]] || fail "the film is gone"
ok "off again: as before the first time, the files are where they were"

"$S" on || fail "a second time"
c -c /tmp/jar -H 'Content-Type: application/json' -d '{"username":"anna","password":"Pass-of-anna-1"}' https://localhost/api/v1/session >/dev/null
libs() { c -b /tmp/jar https://localhost/api/v1/media/libraries/status | grep -o '"path": *"[^"]*"' | sort | tr '\n' ' '; }
[[ "$(libs)" == *Видео* ]] || fail "the library is gone: $(libs)"
"$S" folder-remove Видео
for _ in $(seq 40); do [[ "$(libs)" != *Видео* ]] && break; sleep 0.5; done
[[ "$(libs)" != *Видео* ]] || fail "the library stayed"
[[ -z "$(ls -A /var/srv/media)" ]] || fail "in Media: $(ls -A /var/srv/media)"
"$S" folder-add video /var/home/anna/Видео
for _ in $(seq 40); do [[ "$(libs)" == *Видео* ]] && break; sleep 0.5; done
[[ "$(libs)" == *Видео* ]] || fail "no library after adding the folder again"
ok "a folder goes and comes while the server is on"

# People of the server write in Media, and root mounts there: somebody who keeps
# putting a link in the place of the folder must not get it mounted elsewhere.
"$S" off
usermod -aG alpha-users boris
mkdir -m 0700 /etc/victim.d
cat > /usr/local/swap.py <<'P'
import ctypes, os
c, m, l = ctypes.CDLL(None), "/var/srv/media/Видео".encode(), b"/var/srv/media/.swap%d" % os.getpid()
while True:
    try: os.symlink("/etc/victim.d", l)
    except OSError: pass
    while c.renameat2(-100, m, -100, l, 2): pass
    try: os.rename(l, l + b"-%d" % os.urandom(1)[0])
    except OSError: pass
P
# As the test found them: a mount that the swap carried off has another name.
away() { { grep -o '/var/srv/media/[^ ]*' /proc/self/mountinfo || true; } | while read -r m; do umount -l "$(printf '%b' "$m")" 2>/dev/null || true; done; }
for _ in 1 2 3 4; do systemd-run -q --uid=boris --slice=swap python3 /usr/local/swap.py; done
there=0
for _ in $(seq 300); do
    "$S" mount 2>/dev/null
    ! grep -q ' /etc/victim.d ' /proc/self/mountinfo || fail "a link in Media led the mount to /etc"
    [[ "$(stat -c %a /etc/victim.d)" == 700 ]] || fail "a link in Media led chmod to /etc"
    ! grep -q ' /var/srv/media/' /proc/self/mountinfo || there=$((there + 1))
    away
    rm -rf --one-file-system /var/srv/media/Видео 2>/dev/null || true # It is swapped even now.
done
systemctl stop swap.slice
away
find /var/srv/media -mindepth 1 -delete
rmdir /etc/victim.d
((there > 0)) || fail "nothing was mounted at all"
"$S" on || fail "on after that"
ok "a link in Media does not lead the folder anywhere ($there of 300 mounted)"
EOS

log "A restart with the server on, then power cuts halfway"
"${ENGINE}" restart -t 30 "${NAME}" >/dev/null
part <<'EOS'
booted; until_state on
[[ -e "/var/srv/media/Видео/Stalker (1979)/Stalker.1979.mkv" ]] || fail "no folder after a restart"
ok "on after a restart"
printf off > /var/lib/kinolune-server/pending; sync
EOS
"${ENGINE}" kill "${NAME}" >/dev/null; "${ENGINE}" start "${NAME}" >/dev/null
part <<'EOS'
booted; until_state off
nothing
ok "a power cut while turning off: off"
printf on > /var/lib/kinolune-server/pending; sync
EOS
"${ENGINE}" kill "${NAME}" >/dev/null; "${ENGINE}" start "${NAME}" >/dev/null
part <<'EOS'
booted; until_state on
ok "a power cut while turning on: on"
"$S" off
mkdir -p /etc/systemd/system/alpha-media.service.d
printf '[Service]\nExecStart=\nExecStart=/usr/bin/false\nRestart=no\n' > /etc/systemd/system/alpha-media.service.d/broken.conf
systemctl daemon-reload
[[ "$(why "$S" on)" == did_not_start ]] || fail "a broken server is on"
nothing
ok "what does not start leaves nothing behind"
EOS
log "The server inside Desktop: OK"
