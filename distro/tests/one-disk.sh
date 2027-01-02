#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Sourced by vm-install.sh with ONLY_ONE_DISK=1 (DIST-077): the installed system has one disk,
# and everything a person keeps has to live on it: a film by the steps of the page, a shared
# folder with an earlier version, an app, a personal folder; then an update, a rollback and a
# power cut.
ADMIN_TESTS="${DISTRO_DIR}/admin/tests"
OUT="${W}/one-disk"
UI_V1="0.0.1-install.1"
UI_V2="0.0.1-install.2"
[[ -z "${PA_TMDB_API_KEY:-}" ]] || export UI_POSTERS=1
export UI_V1 UI_V2 UI_USER=admin UI_PASS=kinolune-test-pw UI_ONE_DISK=1
export UI_URL="https://127.0.0.1:${VM_ADMIN_PORT}/" UI_MEDIA="https://127.0.0.1:${MEDIA_PORT}"
POOL=/var/srv/pools/media
rm -rf "${OUT:?}"
mkdir -p "${OUT}"
chmod 0777 "${OUT}"
vm_put "${W}/admin.sh" /root/admin.sh
source "${ADMIN_TESTS}/browser.sh"

# json EXPRESSION: of the answer d on stdin.
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
pool_of() { admin GET /api/v1/storage | json "[(p['name'], p.get('system'), p.get('encrypted', False), p['mounted'], p['health']['state'], [m['device'] for m in p['health']['members']]) for p in d['pools']]"; }
ENC=$([[ "${VM_ENCRYPT}" == 1 ]] && echo True || echo False)
WHERE="[('media', True, ${ENC}, True, 'ok', ['/dev/nvme0n1p4'])]"
wait_pool media ok 120
check "the page shows the storage on the system disk" test "$(pool_of)" = "${WHERE}"
for call in "POST /api/v1/storage/pools/media/detach {\"admin_password\":\"${UI_PASS}\"}" \
            "DELETE /api/v1/storage/pools/media {\"confirm\":\"media\",\"admin_password\":\"${UI_PASS}\"}"; do
    read -r method path body <<< "${call}"
    out="$(admin "${method}" "${path}" "${body}" 2>&1 || true)"
    check "${method} ${path##*/} is refused: ${out//$'\n'/ }" grep -q system_disk <<< "${out}"
done

browser ui_first_film.py || die "the way to the first film failed (screenshots in ${OUT})"
sum_of() { vm "sha256sum '$1' | cut -d' ' -f1"; }
FILM_AT="$(vm "find ${POOL}/media -name '${FILM}' -not -path '*/.*'")"
SUM="$(sha256sum "${OUT}/${FILM}" | cut -d' ' -f1)"
check "the film is on the storage (${FILM_AT})" test "$(sum_of "${FILM_AT}")" = "${SUM}"

browser ui_library.py || die "the library page failed (screenshots in ${OUT})"
check "the film came back from the trash whole" test "$(sum_of "${FILM_AT}")" = "${SUM}"

log "A shared folder, its earlier version, an app, a personal folder"
# The folder was made by the steps of the page.
DIR="${POOL}/shares/$(admin GET /api/v1/sharing | json "next(x['folder']['dir'] for x in d['shares'] if x['name'] == 'Документи')")"
vm "echo first > '${DIR}/letter.txt'"
for sub in media:shares @system:users; do
    admin POST /api/v1/snapshots "{\"pool\":\"${sub%:*}\",\"subvolume\":\"${sub#*:}\"}" >/dev/null || die "FAILED: no version of ${sub}"
done
vm "echo second > '${DIR}/letter.txt'; echo mine > /var/srv/users/admin/note.txt; chown admin: /var/srv/users/admin/note.txt"
check "the earlier version is there" vm "grep -rqx first ${POOL}/snapshots/shares/"
check "versions of the personal folders are on the same part of the disk" test "$(vm "btrfs subvolume list ${POOL} | grep -c '@users'")" -ge 2

admin POST /api/v1/apps '{"pool":"media","catalog":"freshrss"}' >/dev/null
app() { admin GET /api/v1/apps | json "next((' '.join([a['id'], a.get('status', {}).get('state') or '-', a.get('phase') or '-', a.get('error') or '']) for a in d['apps']), 'none')"; }
for _ in $(seq 1 120); do
    state="$(app || true)"
    [[ "${state}" == *" running - "* ]] && break
    sleep 5
done
check "the app runs (${state})" test "${state}" != "${state/ running - /}"
answers() { for _ in $(seq 1 40); do vm "curl -fsSL -m 5 -o /dev/null http://127.0.0.1:8082/" 2>/dev/null && return 0; sleep 5; done; return 1; }
check "the page of the app answers" answers
check "the data of the app is on the storage" vm "test -n \"\$(ls -A ${POOL}/apps/freshrss)\""

kept() { # kept WHEN
    wait_pool media ok 300
    check "$1: the storage is the same" test "$(pool_of)" = "${WHERE}"
    check "$1: the film is whole" test "$(sum_of "${FILM_AT}")" = "${SUM}"
    check "$1: the folder and its version" test "$(vm "cat '${DIR}/letter.txt' /var/srv/users/admin/note.txt; grep -rhx first ${POOL}/snapshots/shares/ | head -1" | tr '\n' ' ')" = "second mine first "
    check "$1: the personal folders and the copies of Macs are on it" test "$(source_of /var/srv/users) $(source_of /var/srv/timemachine)" = "$(source_of ${POOL}) $(source_of ${POOL})"
    check "$1: the app answers" answers
    check "$1: no failed units" test -z "$(vm systemctl --failed --no-legend --plain | grep -v '^$' || true)"
}
kept "now"
vm "df -h /var ${POOL}; free -m" | tee "${OUT}/room.txt"

log "Every page of the web control"
mkdir -p "${OUT}/walk"
chmod 0777 "${OUT}/walk"
browser ui_walk.py || die "something is wrong on the pages above (pictures in ${OUT}/walk)"

log "An update and a rollback from the page"
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:v2" "${UI_V2}"
"${ENGINE}" tag "${LOCAL_REPO}:v2" "${LOCAL_REPO}:dev"
"${ENGINE}" push -q "${LOCAL_REPO}:dev" >/dev/null
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' > /etc/containers/registries.conf.d/50-alpha-local.conf"
browser ui_update_rollback.py || die "the update from the page failed (screenshots in ${OUT})"
wait_ssh
check "the first version is back" test "$(vm 'sed -n s/^ALPHA_OS_VERSION=//p /usr/share/alpha/version')" = "${UI_V1}"
kept "after an update and a rollback"

# BUG-852: how the system went down the last time.
codes() { admin GET /api/v1/notices | json "' '.join(sorted(n['code'] for n in d['notices'] or [] if n['code'] in ('stopped_hard', 'crashed')))"; }
check "restarts in order are no news" test -z "$(codes)"
check "the kernel restarts after a crash" vm "grep -qw panic=30 /proc/cmdline && test \"\$(cat /proc/sys/kernel/panic)\" = 30"
check "a server does not sleep" vm "! systemctl suspend 2>/dev/null && busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager HandleSuspendKey HandleLidSwitch | grep -c ignore | grep -qx 2"
check "the screen rests after ten minutes" vm "test \"\$(cat /sys/module/kernel/parameters/consoleblank)\" = 600"
check "the watchdog is on" vm "systemctl show -p RuntimeWatchdogUSec | grep -qx 'RuntimeWatchdogUSec=2min' && grep -qx active /sys/class/watchdog/watchdog0/state"

log "The power goes"
"${QEMU_EXEC_ARR[@]}" sh -c "kill -9 \$(cat '${W}/qemu.pid')"
sleep 3
"${QEMU_EXEC_ARR[@]}" rm -f "${W}/qemu.pid"
vm_start power-cut \
    -drive "file=${W}/target.raw,format=raw,if=none,id=nvm,cache=unsafe" \
    -device "nvme,serial=${NVME_SERIAL},drive=nvm"
wait_ssh
vm systemctl is-system-running --wait >/dev/null || true
kept "after a power cut"
check "the power cut is told" test "$(codes)" = stopped_hard

log "The kernel crashes"
boot_id() { vm cat /proc/sys/kernel/random/boot_id; }
before="$(boot_id)"
vm "echo 1 > /proc/sys/kernel/sysrq; (sleep 1; echo c > /proc/sysrq-trigger) >/dev/null 2>&1 &" || true
sleep 40
wait_ssh
check "it restarted by itself" test "$(boot_id)" != "${before}"
vm systemctl is-system-running --wait >/dev/null || true
kept "after a crash"
check "the crash is told" test "$(codes)" = "crashed stopped_hard"
reason="$(admin GET /api/v1/notices | json "next(n['params']['reason'] for n in d['notices'] if n['code'] == 'crashed')")"
check "with its reason: ${reason}" grep -qi sysrq <<< "${reason}"
# loadkeys: of Fedora itself, the keyboard is set all the same.
DENIED="$(vm "journalctl -o cat --no-pager _TRANSPORT=audit | grep 'avc: *denied' | grep 'permissive=0' | grep -v -e '{ mac_admin } .*comm=\"chcon\"' -e '{ dac_override } .*comm=\"loadkeys\"' | sort -u | head -20" || true)"
check "SELinux refused nothing: ${DENIED}" test -z "${DENIED}"
log "ALL CHECKS OF ONE DISK PASSED"
