#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-045: the start sound in QEMU, recorded from a virtual sound card to a file.
#   distro/tests/vm-start-sound.sh [desktop|server]   # ~40 min, needs what vm-greenboot.sh needs,
#                                                     # numpy, Pillow, ffmpeg; nothing is heard
# Desktop:
#  1. played once at every start; in step with the light on the moon (OFFSET_LIMIT, ms) after
#     power on and after a restart. The very first start of a new disk is slow: only once;
#  2. after it WirePlumber has its outputs and the player of the app is heard;
#  3. muted, or switched off: silence;
#  4. the start is not slower than without the sound (START_LIMIT, seconds);
#  5. the restart for an update is silent, the start after the health check is not.
# Server: a sound card, and nothing is played.
# Recordings and journals are kept in OUT (default distro/.work/start-sound).
# Env: ENGINE, QEMU_EXEC, VM_UEFI (see run-vm.sh), IMAGE=tag, KEEP=1, ROUNDS (5).
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

EDITION="${1:-desktop}"
case "${EDITION}" in
    server) repo=alpha-os build=() ;;
    desktop) repo=alpha-os-desktop build=(--desktop); export VM_DISK_SIZE="${VM_DISK_SIZE_DESKTOP:-24G}" VM_MEM_MB="${VM_MEM_MB_DESKTOP:-4096}" ;;
    *) die "server or desktop?" ;;
esac
mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"
LOCAL_REPO="localhost:${REGISTRY_PORT}/${repo}"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/${repo}"
OUT="${OUT:-${WORK_DIR}/start-sound}"
ROUNDS="${ROUNDS:-5}"
OFFSET_LIMIT="${OFFSET_LIMIT:-250}"
START_LIMIT="${START_LIMIT:-0.5}"
DISK="${WORK_DIR}/disk-start-sound.raw"
TV_USER=viewer
rm -rf "${OUT}"
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"
CARD="${OUT}/card.wav"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }
us() { vm "systemd-run --quiet --user --machine=${TV_USER}@.host --pipe --wait --collect $*"; }
sound() { python3 "${DISTRO_DIR}/tests/vm_sound.py" "$@"; }

failures=0
bad() { printf '\033[1;31mFAIL:\033[0m %s\n' "$*" >&2; failures=$((failures + 1)); }
stop_vm() {
    local pid
    pid="$("${QEMU_EXEC_ARR[@]}" cat "${WORK_DIR}/qemu.pid" 2>/dev/null || true)"
    [[ -z "${pid}" ]] || "${QEMU_EXEC_ARR[@]}" kill "${pid}" 2>/dev/null || true
    "${QEMU_EXEC_ARR[@]}" rm -f "${WORK_DIR}/qemu.pid" "${WORK_DIR}/qmp.sock" 2>/dev/null || true
    sleep 2
}
cleanup() {
    [[ "${KEEP:-0}" != 1 ]] || return 0
    stop_vm
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
    rm -f "${DISK}"
}
trap cleanup EXIT
wait_for() { # wait_for SECONDS WHAT CMD...
    local limit="$1" what="$2" start
    shift 2
    start="$(date +%s)"
    until "$@" >/dev/null 2>&1; do
        (($(date +%s) - start < limit)) || die "not within ${limit} s: ${what}"
        sleep 1
    done
}
boot_id() { vm cat /proc/sys/kernel/random/boot_id 2>/dev/null || true; }
restarted() { local now; now="$(boot_id)"; [[ -n "${now}" && "${now}" != "$1" ]]; }
settled() {
    wait_for 420 "SSH (see ${WORK_DIR}/serial.log)" vm true
    vm systemctl is-system-running --wait >/dev/null || true
    [[ "${EDITION}" == server ]] || wait_for 180 "the session" vm "pgrep -x -u ${TV_USER} kinolune"
}
journal() { vm "journalctl -b -o short-monotonic --no-pager" > "${OUT}/$1.journal"; }
said() { vm "journalctl -b -o cat --no-pager -u kinolune-start-sound"; }
# start NAME: restarts, watches the screen and the card, keeps everything.
start() {
    local old
    old="$(boot_id)"
    vm systemctl reboot || true
    sound watch "${WORK_DIR}/qmp.sock" "${CARD}" "${OUT}/$1.npz" 40
    wait_for 420 "the machine restarted" restarted "${old}"
    settled
    journal "$1"
}
value() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], "none"))' "${OUT}/$1.json" "$2"; }
measure() {
    sound step "${OUT}/$1.npz" "${CARD}" "${DISTRO_DIR}/branding/plymouth/kinolune" \
        "${DISTRO_DIR}/desktop/rootfs/usr/share/kinolune-os/start-sound.wav" > "${OUT}/$1.json"
    log "$1: $(cat "${OUT}/$1.json") | $(said | grep -E "playing|silent" || echo "no word of it")"
}
once() { # once NAME
    measure "$1"
    [[ "$(value "$1" played)" == 1 ]] || bad "$1: played $(value "$1" played) times"
}
heard() { # heard NAME: once, in step
    local offset
    once "$1"
    offset="$(value "$1" offset_ms)"
    [[ "${offset}" != none ]] || { bad "$1: no offset"; return 0; }
    ((${offset#-} <= OFFSET_LIMIT)) || bad "$1: ${offset} ms from the light, the limit is ${OFFSET_LIMIT} ms"
}
quiet() { # quiet NAME REASON
    measure "$1"
    [[ "$(value "$1" played)" == 0 ]] || bad "$1: the start sound was played"
    [[ -z "${2:-}" ]] || said | grep -F "silent: $2" >/dev/null || bad "$1: expected «$2»"
}

if [[ -z "${IMAGE:-}" ]]; then
    IMAGE="${LOCAL_REPO}:start-sound"
    ALPHA_SIGNATURE_POLICY=off "${DISTRO_DIR}/scripts/build-image.sh" "${build[@]}" "${IMAGE}" 0.0.6-test.1
fi
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" docker.io/library/registry:3 >/dev/null
push() { "${ENGINE}" tag "$1" "${LOCAL_REPO}:sound"; "${ENGINE}" push -q "${LOCAL_REPO}:sound" >/dev/null; }
push "${IMAGE}"
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:sound" "${VM_REPO}:sound" "${DISK}" "${KEY}.pub"

# --- 1. power on, a restart -----------------------------------------------------------------------
power_on() { # power_on NAME
    VM_SCREEN=1920x1080 VM_SOUND="${CARD}" "${DISTRO_DIR}/scripts/run-vm.sh" "${DISK}"
    sound watch "${WORK_DIR}/qmp.sock" "${CARD}" "${OUT}/$1.npz" 60
    settled
    journal "$1"
}
power_on 1-power-on
if [[ "${EDITION}" == server ]]; then
    vm "test ! -e /usr/share/kinolune-os/start-sound.wav && ! systemctl cat kinolune-start-sound.service" >/dev/null 2>&1 \
        || bad "the Server edition has the start sound"
    vm "grep -q . /proc/asound/pcm" || bad "no sound card in the machine: silence proves nothing"
    quiet 1-power-on
    [[ "$(value 1-power-on loudest)" == 0 ]] || bad "something was played: $(cat "${OUT}/1-power-on.json")"
    ((failures == 0)) || die "${failures} checks failed; see ${OUT}"
    log "OK the Server edition is silent"
    exit 0
fi
once 1-power-on
mv "${CARD}" "${OUT}/card-first.wav" # QEMU keeps its open file
vm systemctl poweroff || true
wait_for 90 "the machine is off" bash -c "! kill -0 $("${QEMU_EXEC_ARR[@]}" cat "${WORK_DIR}/qemu.pid")"
stop_vm
power_on 2-power-on-again
heard 2-power-on-again
start 2-restart
heard 2-restart

# --- 2. PipeWire and the app afterwards -------------------------------------------------------------
us "wpctl status" > "${OUT}/wpctl.txt" || true
us "wpctl inspect @DEFAULT_AUDIO_SINK@" > "${OUT}/sink.txt" || true
grep -q 'node.name = "alsa_output' "${OUT}/sink.txt" || bad "WirePlumber has no output: $(tr '\n' ' ' < "${OUT}/wpctl.txt" | cut -c1-300)"
python3 - "${OUT}/tone.wav" <<'EOF'
import math, struct, sys, wave
with wave.open(sys.argv[1], "wb") as f:
    f.setnchannels(2); f.setsampwidth(2); f.setframerate(48000)
    f.writeframes(b"".join(struct.pack("<hh", *[int(12000 * math.sin(2 * math.pi * 1000 * i / 48000))] * 2) for i in range(48000 * 15)))
EOF
vm "cat > /run/tone.wav && chmod 644 /run/tone.wav" < "${OUT}/tone.wav"
us "timeout 6 paplay /run/tone.wav" >/dev/null 2>&1 &
sound watch "${WORK_DIR}/qmp.sock" "${CARD}" "${OUT}/3-pipewire.npz" 10
sound tone "${OUT}/3-pipewire.npz" "${CARD}" 1000 > "${OUT}/3-pipewire.json"
log "a program through PipeWire: $(cat "${OUT}/3-pipewire.json")"
python3 -c "import sys; sys.exit(float(sys.argv[1]) < 0.8)" "$(value 3-pipewire tone)" || bad "PipeWire is not heard after the start sound"
# The app of TV mode itself plays a film, the way its release test does (PKG-021), in the
# session right after the start sound. On a new machine the first page is the greeting: "Skip"
# in the corner comes first.
scr() { python3 "${DISTRO_DIR}/tests/vm_screen.py" "${WORK_DIR}/qmp.sock" "$@"; }
scr click 950 45
sleep 6
ffmpeg -v error -y -f lavfi -i testsrc=size=640x360:rate=25 -f lavfi -i sine=frequency=1000:sample_rate=48000 -t 25 \
    -c:v mpeg4 -q:v 6 -c:a aac "${OUT}/tone.mkv"
vm "cat > /var/tmp/tone.mkv && chmod 644 /var/tmp/tone.mkv
    echo 'export KINOLUNE_SMOKE_PLAY=/var/tmp/tone.mkv' > /etc/profile.d/kinolune-smoke.sh" < "${OUT}/tone.mkv"
start 3-app
once 3-app
scr shot "${OUT}/3-app.png"
sound tone "${OUT}/3-app.npz" "${CARD}" 1000 > "${OUT}/3-app-tone.json"
log "the player of the app after the start sound: $(cat "${OUT}/3-app-tone.json")"
python3 -c "import sys; sys.exit(float(sys.argv[1]) < 0.8)" "$(value 3-app-tone tone)" || bad "the app is not heard after the start sound"
vm "tr '\\0' '\\n' < /proc/\$(pgrep -xo -u ${TV_USER} kinolune)/environ | grep SMOKE; rm /etc/profile.d/kinolune-smoke.sh" >&2 || bad "the variable did not reach the app"

# --- 3. muted, switched off ---------------------------------------------------------------------------
us "wpctl set-mute @DEFAULT_AUDIO_SINK@ 1" || bad "wpctl set-mute"
sleep 5 # WirePlumber writes its memory a moment later
start 4-muted
quiet 4-muted "the sound was muted"
us "wpctl set-mute @DEFAULT_AUDIO_SINK@ 0" || bad "wpctl set-mute"
us "/usr/bin/kinolune-start-sound off" || bad "kinolune-start-sound off"
sleep 5
start 5-switched-off
quiet 5-switched-off "switched off in the settings"
us "/usr/bin/kinolune-start-sound on" || bad "kinolune-start-sound on"

# --- 4. times -------------------------------------------------------------------------------------------
# Starts with and without take turns, on one deployment: a busy host slows both down alike. One
# start differs from the next by up to a second, so the middle one of ROUNDS counts.
one_start() { # one_start with|without
    local old
    if [[ "$1" == with ]]; then
        vm "systemctl unmask kinolune-start-sound.service; rm -f /etc/modules-load.d/kinolune-sound.conf" >/dev/null 2>&1
    else
        vm "systemctl mask kinolune-start-sound.service; ln -sf /dev/null /etc/modules-load.d/kinolune-sound.conf" >/dev/null 2>&1
    fi
    old="$(boot_id)"
    vm systemctl reboot || true
    wait_for 420 "the machine restarted" restarted "${old}"
    settled
    vm "echo $1 \$(systemctl show -P ActiveEnterTimestampMonotonic plasmalogin.service) \
        \$(journalctl -b -o short-monotonic --no-pager | sed -n 's/^\[ *\([0-9.]*\)\].*kinolune-session.*opening .*/\1/p' | head -1) \
        \$(journalctl -b -o cat --no-pager -u kinolune-start-sound | grep -c playing)" >> "${OUT}/rounds.txt"
}
for ((i = 0; i < ROUNDS; i++)); do
    if ((i % 2)); then one_start without; one_start with; else one_start with; one_start without; fi
done
one_start with
cat "${OUT}/rounds.txt" >&2
python3 - "${OUT}/rounds.txt" "${START_LIMIT}" <<'EOF' | tee "${OUT}/times.txt" >&2 || bad "the start is slower by more than ${START_LIMIT} s"
import statistics, sys
rows = [line.split() for line in open(sys.argv[1])]
def middle(kind, column, unit):
    return statistics.median(float(r[column]) / unit for r in rows if r[0] == kind)
login = [middle(k, 1, 1e6) for k in ("with", "without")]
session = [middle(k, 2, 1) for k in ("with", "without")]
print("kernel to login manager: %.2f s with the sound, %.2f s without; to the session: %.2f s, %.2f s" % (*login, *session))
if any(r[3] != ("1" if r[0] == "with" else "0") for r in rows):
    print("a start that should have played was silent, or the other way round")
    sys.exit(1)
sys.exit(max(login[0] - login[1], session[0] - session[1]) > float(sys.argv[2]))
EOF
vm "rpm-ostree kargs --append=kinolune.start-sound=0" >/dev/null
start 5-kernel-argument
quiet 5-kernel-argument
[[ -z "$(said | grep -E 'playing|silent' || true)" ]] || bad "kinolune.start-sound=0 does not switch the service off"
vm "rpm-ostree kargs --delete=kinolune.start-sound=0" >/dev/null
start 6-new-deployment # the arguments make a new deployment, for the machine that is an update
quiet 6-new-deployment "the first start after an update"
wait_for 240 "health checks" vm "cmp /var/lib/kinolune-start-sound/last /var/lib/kinolune-start-sound/healthy"

# --- 5. an update ----------------------------------------------------------------------------------------
printf 'FROM %s\nRUN sed -i "s/^ALPHA_OS_VERSION=.*/ALPHA_OS_VERSION=0.0.6-test.2/" /usr/share/alpha/version\n' "${IMAGE}" \
    > "${WORK_DIR}/Containerfile.sound2"
"${ENGINE}" build -q -t "${LOCAL_REPO}:sound2" -f "${WORK_DIR}/Containerfile.sound2" "${WORK_DIR}" >/dev/null
push "${LOCAL_REPO}:sound2"
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' > /etc/containers/registries.conf.d/50-alpha-local.conf
    bootc upgrade" >&2
start 7-update
vm "grep -q 0.0.6-test.2 /usr/share/alpha/version" || die "the update is not there"
quiet 7-update "the first start after an update"
wait_for 240 "health checks" vm "cmp /var/lib/kinolune-start-sound/last /var/lib/kinolune-start-sound/healthy"
start 8-after-update
heard 8-after-update

((failures == 0)) || die "${failures} checks failed; see ${OUT}"
log "OK the start sound; recordings in ${OUT}"
