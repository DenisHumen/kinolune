#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-045: when the start sound plays, on which output and how loud, with a
# made-up machine in a folder. Seconds, no root, no sound card, nothing is heard.
#   distro/desktop/tests/start-sound-test.sh
# Needs bash, coreutils, awk, util-linux, python3. With alsa-utils (REAL_ALSA=1
# demands it) the real aplay also plays into a file and the result is measured.
# shellcheck disable=SC2015,SC2016 # fail ends the test; the stand-ins expand their own variables
set -euo pipefail
DESKTOP="$(cd "$(dirname "$0")/.." && pwd)"
ROOTFS="${DESKTOP}/rootfs"
PLAYER="${ROOTFS}/usr/libexec/kinolune/kinolune-start-sound-play"
WAV="${ROOTFS}/usr/share/kinolune-os/start-sound.wav"
REAL_APLAY="$(command -v aplay || true)"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
export KL_ROOT="${T}/root" T
mkdir -p "${T}/bin"
OLD_PATH="${PATH}"
export PATH="${T}/bin:${PATH}"
fail() { echo "FAIL: $*" >&2; [[ ! -f "${T}/out" ]] || cat "${T}/out" >&2; exit 1; }
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "${T}/bin/$1"; chmod +x "${T}/bin/$1"; }
stub aplay 'cat > "${T}/played"; exit "$(cat "${T}/aplay-exit" 2>/dev/null || echo 0)"'
stub alsactl 'echo "$*" >> "${T}/alsactl"'
stub amixer 'cat "${T}/amixer-$2" 2>/dev/null'
stub sleep 'exit 0'

R="${KL_ROOT}"
HOME_DIR="${R}/var/home/viewer"
WP="${HOME_DIR}/.local/state/wireplumber"
jack() { # jack CARD DEVICE on|off: the plug of an HDMI output
    printf "numid=7,iface=CARD,name='HDMI/DP,pcm=%s Jack'\n  ; type=BOOLEAN,access=r-------,values=1\n  : values=%s\n" "$2" "$3" >> "${T}/amixer-$1"
}
machine() { # a TV on the second HDMI output of the graphics card, speakers on the board
    rm -rf "${R}" "${T}"/amixer-* "${T}/aplay-exit"
    mkdir -p "${R}"/proc/{asound,1,412} "${R}/run/user/0" "${WP}" "${R}/etc/kinolune" "${R}/usr/share/kinolune-os" \
        "${HOME_DIR}/.local/state/kinolune-session" "${R}"/sys/class/sound/card{0,1} \
        "${R}"/sys/devices/pci0000:00/0000:00:{01.0/0000:01:00.1,1f.3} "${R}/ostree/boot.1/default/abc" "${R}/sys/firmware/efi"
    cp "${WAV}" "${R}/usr/share/kinolune-os/"
    ln -s ../../../devices/pci0000:00/0000:00:01.0/0000:01:00.1 "${R}/sys/class/sound/card0/device"
    ln -s ../../../devices/pci0000:00/0000:00:1f.3 "${R}/sys/class/sound/card1/device"
    cat > "${R}/proc/asound/pcm" << 'PCM'
00-03: HDMI 0 : HDMI 0 : playback 1
00-07: HDMI 1 : HDMI 1 : playback 1
01-00: ALC1220 Analog : ALC1220 Analog : playback 1 : capture 1
01-01: ALC1220 Digital : ALC1220 Digital : playback 1
PCM
    jack 0 3 off
    jack 0 7 on
    echo systemd > "${R}/proc/1/comm"
    echo plymouthd > "${R}/proc/412/comm"
    picture 100
    at 1.50
    system one
    rm -f "${T}/played"
}
at() { echo "$1 9.99" > "${R}/proc/uptime"; }
picture() { echo "412 (plymouthd) S 1 412 412 0 -1 4194560 1 0 0 0 1 1 0 0 20 0 1 0 $1 9 9" > "${R}/proc/412/stat"; }
system() { # the deployment that runs
    echo "BOOT_IMAGE=(hd0) quiet ostree=/ostree/boot.1/default/abc/0 rw" > "${R}/proc/cmdline"
    ln -sfn "../../../deploy/default/deploy/$1.0" "${R}/ostree/boot.1/default/abc/0"
}
restart() { rm -rf "${R}/run/kinolune-start-sound" "${T}/played"; }
healthy() { bash "${ROOTFS}/usr/lib/greenboot/green.d/45_kinolune_start_sound.sh"; }
routes() { printf '[default-routes]\n%s\n' "$1" > "${WP}/default-routes"; }
sink() { printf '[default-nodes]\ndefault.configured.audio.sink=%s\n' "$1" > "${WP}/default-nodes"; }
run() { rm -f "${T}/played"; bash "${PLAYER}" > "${T}/out" 2>&1 || fail "$1: the player must never fail"; }
plays() { # plays WHAT "text of the journal"
    run "$1"
    [[ -s "${T}/played" ]] && grep -qF -- "$2" "${T}/out" || fail "$1: expected '$2'"
    echo "ok: $1"
}
quiet() { # quiet WHAT "reason"
    run "$1"
    [[ ! -e "${T}/played" ]] && grep -qF -- "silent: $2" "${T}/out" || fail "$1: expected silence, '$2'"
    echo "ok: $1"
}
HDMI='alsa_card.pci-0000_01_00.1:output:hdmi-output-1'
BOARD='alsa_card.pci-0000_00_1f.3:output:analog-output-lineout'

# --- where and how loud ---
machine
plays "a new machine plays on the TV, as quiet as PipeWire's default" "playing on hdmi 0,7, gain 0.064,"
quiet "a second run in the same start" "already decided"
machine
routes "${HDMI}={\"mute\":false, \"channelVolumes\":[0.125000, 0.216000], \"channelMap\":[\"FL\", \"FR\"]}"
plays "the TV at the remembered volume" "hdmi 0,7, gain 0.2160,"
machine
routes "${HDMI}={\"volume\":1.0, \"mute\":true, \"channelVolumes\":[0.125, 0.125]}"
quiet "muted before" "the sound was muted"
machine
routes "${BOARD}={\"mute\":true, \"channelVolumes\":[1.0, 1.0]}"
plays "muted speakers do not matter to the TV" "hdmi 0,7, gain 0.064,"
machine
sink alsa_output.pci-0000_00_1f.3.analog-stereo
routes "${BOARD}={\"mute\":false, \"channelVolumes\":[0.2, 0.2]}"
rm -f "${T}/alsactl"
plays "speakers when they were chosen, with the volume of the card" "analog 1,0, gain 1,"
grep -qx -- "--no-lock restore 1" "${T}/alsactl" || fail "the remembered volume of the card"
machine
sink alsa_output.pci-0000_00_1f.3.analog-stereo
routes "${BOARD}={\"mute\":true}"
quiet "the chosen speakers were muted" "the sound was muted"
machine
: > "${T}/amixer-0"; jack 0 3 on; jack 0 7 on
sink alsa_output.pci-0000_01_00.1.hdmi-stereo-extra1
plays "the second of two screens when it was chosen" "hdmi 0,7,"
machine
: > "${T}/amixer-0"; jack 0 3 off; jack 0 7 off
plays "no TV: the speakers" "analog 1,0, gain 1,"
machine
echo "00-00: Generic Analog : Generic Analog : playback 1" > "${R}/proc/asound/pcm"
stub sleep 'echo . >> "${T}/naps"'
rm -f "${T}/naps"
mkdir -p "${R}"/sys/bus/pci/devices/{0000:00:1f.3/sound,0000:00:02.0}
echo 0x040300 > "${R}/sys/bus/pci/devices/0000:00:1f.3/class"
echo 0x030000 > "${R}/sys/bus/pci/devices/0000:00:02.0/class"
plays "no HDMI output at all: the speakers" "analog 0,0, gain 1,"
[[ ! -e "${T}/naps" ]] || fail "waited for a TV that cannot be"
restart
mkdir -p "${R}/sys/bus/pci/devices/0000:01:00.1"
echo 0x040300 > "${R}/sys/bus/pci/devices/0000:01:00.1/class"
plays "the card of the TV never gets ready: the speakers after a while" "analog 0,0, gain 1,"
(($(wc -l < "${T}/naps") == 30)) || fail "the wait for the TV: $(wc -l < "${T}/naps")"
stub sleep 'exit 0'
machine
sink bluez_output.AA_BB.1
quiet "headphones over Bluetooth" "the chosen output is Bluetooth"
machine
: > "${R}/proc/asound/pcm"
quiet "no usable output" "no output"
machine
echo "00-00: HDA Analog (*) :  : playback 1 : capture 1
00-03: HDMI1 (*) :  : playback 1
00-06: DMIC (*) :  : capture 1" > "${R}/proc/asound/pcm"
printf "numid=1,iface=CARD,name='HDMI/DP, pcm=3 Jack'\n  : values=on\n" > "${T}/amixer-0"
plays "a laptop with SOF names" "hdmi 0,3,"
machine
mkdir -p "${WP}/0.6"
routes "${HDMI}={\"mute\":false}"
touch -d '1 hour ago' "${WP}/default-routes"
printf '[default-routes]\n%s\n' "${HDMI}={\"mute\":true}" > "${WP}/0.6/default-routes"
quiet "the newest memory of WirePlumber counts" "the sound was muted"
machine
echo 1 > "${T}/aplay-exit"
run "a card that refuses"
grep -q "silent: aplay did not finish" "${T}/out" || fail "a card that refuses"
echo "ok: a card that refuses is not an error"

# --- switches ---
machine
switch() {
    HOME="${HOME_DIR}" KL_RUN="${T}/klrun" KL_BOOT_ID_FILE=/dev/null KL_LIB="${ROOTFS}/usr/libexec/kinolune/session-lib.sh" \
        env -u XDG_STATE_HOME bash "${ROOTFS}/usr/bin/kinolune-start-sound" "$@"
}
[[ "$(switch --status)" == on ]] || fail "on by default"
switch off
[[ "$(switch --status)" == off ]] || fail "off"
quiet "switched off in the settings" "switched off in the settings"
restart
stub kdialog 'printf "%s\n" "$@" > "${T}/dialog"; echo "\"sound\""'
LC_ALL=ru_RU.UTF-8 switch --dialog
grep -qx "Включать звук" "${T}/dialog" && [[ "$(tail -n 1 "${T}/dialog")" == off ]] || fail "the dialog shows the state"
plays "switched on again in the dialog" "playing on"
stub kdialog 'exit 1'
switch off; switch --dialog
[[ "$(switch --status)" == off ]] || fail "Cancel changes nothing"
stub kdialog 'echo'
switch on; switch --dialog
[[ "$(switch --status)" == off ]] || fail "an empty box switches off"
machine
echo KINOLUNE_START_SOUND=no > "${R}/etc/kinolune/session.conf"
quiet "switched off for the machine" "KINOLUNE_START_SOUND=no"
grep -qx 'ConditionKernelCommandLine=!kinolune.start-sound=0' "${ROOTFS}/usr/lib/systemd/system/kinolune-start-sound.service" || fail "the kernel argument"

# --- a person or an update ---
machine
plays "the first start of all" "playing on"
healthy; restart
plays "the next start" "playing on"
restart; system two
quiet "the start after an update" "the first start after an update"
restart
quiet "a restart by itself before the health check" "the update has not passed the health check yet"
restart; system one
quiet "the way back from a bad update" "the first start after an update"
restart
plays "after the way back" "playing on"
restart; system two; run "update"; healthy; restart
plays "a healthy update" "playing on"

# --- time ---
machine; mkdir "${R}/run/user/1000"
quiet "a session is open" "a session is open already"
machine; at 95.00
quiet "a card plugged in later" "the sound card came long after the start"
stream() { # stream MS WHAT: so much silence, then the file
    python3 - "${T}/played" "${WAV}" "$1" << 'PY' || fail "$2: the stream"
import sys
played, wav = (open(p, "rb").read() for p in sys.argv[1:3])
sys.exit(played != bytes(int(sys.argv[3]) * 192) + wav[44:])
PY
}
lead() { # lead UPTIME MS WHAT: plymouthd began at 1.00 s, the picture at 1.20 s
    machine; at "$1"
    plays "$3" "after $2 ms"
    stream "$2" "$3"
}
lead 1.25 350 "the light is about to be born: wait for it"
lead 1.50 200 "the light is born now"
lead 3.75 1000 "wait for the light to flood the moon"
lead 4.60 600 "wait for the flash in the play button"
lead 2.20 200 "the light is too far away: begin at once"
lead 8.80 800 "the light of the next round"
machine; rm "${R}/proc/412/comm"
plays "without a picture" "after 200 ms, picture none"
machine; at 5.00; rmdir "${R}/sys/firmware/efi"
plays "BIOS, the graphics driver is not there: no picture yet" "after 200 ms, picture none"
machine; at 5.00; rmdir "${R}/sys/firmware/efi"; mkdir -p "${R}/dev/dri"; : > "${R}/dev/dri/card0"
PATH="${OLD_PATH}" sleep 1.7
plays "BIOS: the picture is as old as the screen" "picture 1"
age="$(sed -n 's/.*picture \([0-9]*\) ms old/\1/p' "${T}/out")"
((age >= 1650 && age < 2600)) || fail "BIOS: ${age} ms"

# --- the file ---
python3 - "${WAV}" << 'PY' || fail "the sound file"
import array, sys, wave
with wave.open(sys.argv[1]) as f:
    assert (f.getframerate(), f.getnchannels(), f.getsampwidth()) == (48000, 2, 2)
    assert f.getnframes() <= 3.5 * 48000
    pcm = array.array("h", f.readframes(f.getnframes()))
peak = max(map(abs, pcm))
assert 0.05 < peak / 32768 < 0.16, peak            # quiet: about -18 dB
assert max(map(abs, pcm[:480])) < 40                # begins and ends in silence
assert max(map(abs, pcm[-960:])) == 0
PY
[[ "$(head -c 4 "${WAV}")" == RIFF && "$(tail -c +37 "${WAV}" | head -c 4)" == data ]] || fail "the header is not 44 bytes"
echo "ok: the file is quiet, short and begins and ends in silence"

# --- Server stays silent ---
if grep -rqi "start-sound" "${DESKTOP}/../rootfs" "${DESKTOP}/../packages.txt" "${DESKTOP}/shared-files.txt"; then
    fail "the Server edition must not have the start sound"
fi
echo "ok: nothing of it in the Server edition"

# --- the real aplay, into a file ---
if [[ -n "${REAL_APLAY}" ]]; then
    rm "${T}/bin/aplay"
    machine
    routes "${HDMI}={\"mute\":false, \"channelVolumes\":[0.25, 0.25]}"
    KL_PCM="file:'${T}/alsa.raw',raw" PATH="${T}/bin:${OLD_PATH}" run "the real aplay"
    grep -q "silent" "${T}/out" && fail "the real aplay"
    python3 - "${T}/alsa.raw" "${WAV}" << 'PY' || fail "what the real aplay wrote"
import array, sys
out, wav = (array.array("h", open(p, "rb").read()[skip:]) for p, skip in zip(sys.argv[1:3], (0, 44)))
at = 200 * 96  # ms of silence, two channels
assert not any(out[:at])
body = out[at : at + len(wav)]
assert len(body) == len(wav), (len(out), len(wav))
assert max(abs(a - b * 0.25) for a, b in zip(body, wav)) <= 1.01
PY
    echo "ok: the real aplay: silence, then the sound at a quarter"
elif [[ "${REAL_ALSA:-}" == 1 ]]; then
    fail "no aplay here"
else
    echo "skipped: no alsa-utils, the real aplay was not tried"
fi
echo "PASS: start sound"
