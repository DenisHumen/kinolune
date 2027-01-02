#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Smoke test of the installer ISO (DIST-007): boot it in QEMU with UEFI (OVMF) and drive
# the installer on the serial console.
#
#   distro/tests/iso-boot.sh ISO [LOG]        # LOG: serial transcript (default next to ISO)
#
# Checks: the GRUB menu shows "Install Kinolune OS"; the live system boots to the
# full-screen installer (TUI, DIST-006; it owns tty1, not kmscon), which offers the empty
# NVMe and explains why the ISO drive is not offered; Ctrl+C leads to the text menu; the
# page for a phone (DIST-021) answers only with the PIN of the first screen; the text
# menu lists the disks; in its shell the live system is Kinolune OS and the offline OS
# image (payload) is in containers-storage; the installer passes a dry run on the NVMe,
# from an answer file and through every TUI screen (wrong disk name refused).
#
# FIRMWARE=bios boots it with SeaBIOS instead (BUG-426): the first screen says that UEFI is
# needed, no key leads past it, the installer refuses an answer file too, and the disk
# keeps every byte.
#
# Requirements: qemu-system-x86_64, OVMF, /dev/kvm, python3. ~3-5 minutes with KVM.
# Env: QEMU_EXEC  prefix for qemu and kill, e.g. "docker exec my-qemu" (container on the
#                 host network, sharing the ISO directory under the same path);
#      OVMF_CODE, OVMF_VARS  firmware paths as seen by QEMU;
#      PAYLOAD_TARGET  ref expected in the ISO (default ghcr.io/denishumen/alpha-os:stable);
#      EDITION=desktop the ISO of build-iso.sh --desktop (DIST-042): INSTALL is 0, 1 or web;
#                      after the installation the user signs in on the serial console and the
#                      choices of the installer are checked, with a second picture SHOT.installed;
#      SERIAL_PORT     TCP port of the serial console on 127.0.0.1 (default 22541);
#      BOOT_TIMEOUT    seconds until the installer prompt (default 600);
#      INSTALL=tui     the same through the TUI screens (DIST-006), plus the saved
#                      repeat-install answer file (yescrypt hash, valid for --dry-run);
#      INSTALL=web     the same from the page of the installer (DIST-021): PIN, answers,
#                      progress, answer file, medium ejected, «Reboot» on the page;
#      INSTALL=1       then install offline from the ISO onto the NVMe (unsigned payload,
#                      ~10 min more), eject the ISO through QMP and reboot with the live
#                      system's own `live_power` (BUG-032: no squashfs errors without the
#                      medium), and boot the installed disk up to its login prompt;
#      ENCRYPT=1       with INSTALL=web: a TPM 2.0 (swtpm), the system disk is encrypted
#                      from the page, and the installed system starts without a question
#                      (DIST-022; the recovery key is tested in vm-install.sh);
#      DISK=emmc|4k    the disk it is installed on: eMMC soldered to the board, as in cheap mini
#                      PCs, or an NVMe with sectors of 4096 bytes (default: NVMe, 512);
#      EMPTY=1         the disk is new, nothing on it (default: the partitions of Windows);
#      OTHER_DISK=1    a second disk, SATA, with somebody's files: the installer offers both, and
#                      after the installation every byte of it is as before;
#      SSH_KEY=f.pub   with INSTALL=1 or web: this key signs root in to the installed system;
#      START=tv        EDITION=desktop: what the installed system opens (default desktop);
#      QMP_PORT        TCP port of the QEMU monitor on 127.0.0.1 (default 22542);
#      WEB_PORT        TCP ports of the page on 127.0.0.1: HTTPS, and plain HTTP on the next
#                      one (default 22543);
#      SHOT            write a PNG of the VGA screen (tty1) when the first installer screen
#                      is up (BUG-033: Cyrillic on the first screen).
set -euo pipefail
export EDITION="${EDITION:-server}" OTHER_DISK="${OTHER_DISK:-0}" EMPTY="${EMPTY:-0}" START="${START:-desktop}"
SSH_KEY="${SSH_KEY:+$(cat "${SSH_KEY}")}"; export SSH_KEY
if [[ "${EDITION}" == desktop ]]; then
    PAYLOAD_TARGET="${PAYLOAD_TARGET:-ghcr.io/denishumen/alpha-os-desktop:stable}"
    VM_MEM_MB="${VM_MEM_MB:-4096}"
fi
source "$(dirname "$0")/../scripts/lib.sh"

ISO="$(realpath "${1:?ISO path required}")"
LOG="${2:-${ISO%.iso}-serial.log}"
PAYLOAD_TARGET="${PAYLOAD_TARGET:-ghcr.io/denishumen/alpha-os:stable}"
SERIAL_PORT="${SERIAL_PORT:-22541}"
QMP_PORT="${QMP_PORT:-22542}"
WEB_PORT="${WEB_PORT:-22543}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}"
INSTALL="${INSTALL:-0}"
FIRMWARE="${FIRMWARE:-uefi}"
ENCRYPT="${ENCRYPT:-0}"
DISK="${DISK:-nvme}"
# shellcheck disable=SC2054 # commas are QEMU's
DISK_NAME=nvme0n1 DISK_DEVICE=(-device nvme,serial=kinolunetarget,drive=nvm) SECTOR=512
# shellcheck disable=SC2054
case "${DISK}" in
    nvme) ;;
    4k) SECTOR=4096 DISK_DEVICE=(-device nvme,serial=kinolunetarget,drive=nvm,logical_block_size=4096,physical_block_size=4096) ;;
    emmc) DISK_NAME=mmcblk0 DISK_DEVICE=(-device sdhci-pci -device emmc,drive=nvm,boot-partition-size=1048576,rpmb-partition-size=131072) ;;
    *) die "DISK is nvme, emmc or 4k" ;;
esac
[[ "${ENCRYPT}" == 0 || "${INSTALL}" == web ]] || die "ENCRYPT=1 needs INSTALL=web"
[[ "${FIRMWARE}" == uefi || "${FIRMWARE}" == bios ]] || die "FIRMWARE is uefi or bios"
[[ "${FIRMWARE}" == uefi || "${INSTALL}" == 0 ]] || die "FIRMWARE=bios cannot install"
[[ "${EDITION}" == server || "${INSTALL}" != tui ]] || die "EDITION=desktop: INSTALL is 0, 1 or web"
W="$(dirname "${ISO}")/iso-boot"
mkdir -p "${W}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"

if [[ "${FIRMWARE}" == uefi && -z "${OVMF_CODE:-}" ]]; then
    for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/OVMF/OVMF_CODE.fd; do
        if "${QEMU_EXEC_ARR[@]}" test -f "${c}"; then OVMF_CODE="${c}"; break; fi
    done
fi
if [[ "${FIRMWARE}" == uefi ]]; then
    [[ -n "${OVMF_CODE:-}" ]] || die "OVMF not found, set OVMF_CODE and OVMF_VARS"
    OVMF_VARS="${OVMF_VARS:-${OVMF_CODE/CODE/VARS}}"
fi

vm_stop() {
    local pid _
    pid="$("${QEMU_EXEC_ARR[@]}" cat "${W}/qemu.pid" 2>/dev/null)" || return 0
    "${QEMU_EXEC_ARR[@]}" kill "${pid}" 2>/dev/null || true
    for _ in $(seq 1 30); do
        "${QEMU_EXEC_ARR[@]}" kill -0 "${pid}" 2>/dev/null || break
        sleep 1
    done
    "${QEMU_EXEC_ARR[@]}" rm -f "${W}/qemu.pid"
}
trap vm_stop EXIT

rm -f "${W}/target.raw"
truncate -s 40G "${W}/target.raw"
# As a mini PC is sold: the partitions of Windows (ESP, MSR, the disk C, recovery).
# QEMU keeps the boot areas of an eMMC and its RPMB at the start of the file: the disk itself is after them.
areas=0; [[ "${DISK}" != emmc ]] || areas=$((2 * 1048576 + 131072))
rm -f "${W}/table.raw"; truncate -s "$((40 * 1073741824 - areas))" "${W}/table.raw"
# The sfdisk of Ubuntu 24.04, where GitHub runs this, knows only sectors of 512 bytes.
sector=(); [[ "${SECTOR}" == 512 ]] || sector=(--sector-size "${SECTOR}")
PATH="${PATH}:/usr/sbin:/sbin" sfdisk -q "${sector[@]}" "${W}/table.raw" <<'EOF'
label: gpt
size=200M, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
size=16M, type=E3C9E316-0B5C-4DB8-817D-F92DF00215AE
size=36G, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Basic data partition"
size=700M, type=DE94BBA4-06D1-4D40-A16A-BFD50179D6AC
EOF
if [[ "${EMPTY}" == 1 ]]; then
    rm -f "${W}/table.raw"
elif [[ "${areas}" == 0 ]]; then
    mv "${W}/table.raw" "${W}/target.raw"
else # The first and the last MiB hold the table and its copy.
    size="$(stat -c %s "${W}/table.raw")"
    for at in 0 "$((size - 1048576))"; do
        dd if="${W}/table.raw" of="${W}/target.raw" bs=128K count=8 conv=notrunc status=none \
            iflag=skip_bytes oflag=seek_bytes skip="${at}" seek="$((at + areas))"
    done
    rm -f "${W}/table.raw"
fi
other_args=()
if [[ "${OTHER_DISK}" == 1 ]]; then
    rm -rf "${W}/other.raw" "${W}/other.files"
    truncate -s 32G "${W}/other.raw"
    echo 'size=+, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Photos"' \
        | PATH="${PATH}:/usr/sbin:/sbin" sfdisk -q --label gpt "${W}/other.raw"
    mkdir "${W}/other.files"
    for n in 1 2 3; do head -c 20M /dev/urandom > "${W}/other.files/photo ${n}.jpg"; done
    PATH="${PATH}:/usr/sbin:/sbin" mkfs.ext4 -q -F -L Photos -E offset=1048576 -d "${W}/other.files" "${W}/other.raw" 8000000k
    sha256sum < "${W}/other.raw" > "${W}/other.before"
    # shellcheck disable=SC2054 # commas are QEMU's
    other_args=(-drive "file=${W}/other.raw,format=raw,if=none,id=other,cache=unsafe" -device ide-hd,drive=other,bus=ide.2,serial=somebodysfiles)
fi
# Somebody looks at the screen of Desktop: that of a TV.
screen_args=()
# shellcheck disable=SC2054
[[ "${EDITION}" != desktop ]] || screen_args=(-vga none -device virtio-vga,xres=1920,yres=1080)
firmware_args=()
if [[ "${FIRMWARE}" == uefi ]]; then
    "${QEMU_EXEC_ARR[@]}" cp "${OVMF_VARS}" "${W}/OVMF_VARS.fd"
    firmware_args=(-drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}"
        -drive "if=pflash,format=raw,file=${W}/OVMF_VARS.fd")
else
    # Something to lose at the start of the disk, where a partition table would go.
    head -c 4M /dev/urandom | dd of="${W}/target.raw" conv=notrunc status=none
    head -c 64M "${W}/target.raw" | sha256sum > "${W}/target.before"
    blocks_before="$(stat -c %b "${W}/target.raw")"
fi

if [[ "${ENCRYPT}" == 1 ]]; then
    "${QEMU_EXEC_ARR[@]}" rm -rf "${W}/tpm" "${W}/swtpm.sock"
    "${QEMU_EXEC_ARR[@]}" mkdir -p "${W}/tpm"
    "${QEMU_EXEC_ARR[@]}" swtpm socket --tpm2 --tpmstate "dir=${W}/tpm" \
        --ctrl "type=unixio,path=${W}/swtpm.sock" --terminate --daemon
    for _ in $(seq 1 20); do "${QEMU_EXEC_ARR[@]}" test -S "${W}/swtpm.sock" && break; sleep 0.5; done
    # shellcheck disable=SC2054 # commas are QEMU's
    firmware_args+=(-chardev "socket,id=chrtpm,path=${W}/swtpm.sock"
        -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0)
fi

log "Booting ${ISO} (${FIRMWARE}, ${VM_CPUS} vCPU, ${VM_MEM_MB} MiB), serial on 127.0.0.1:${SERIAL_PORT}"
nice -n 10 "${QEMU_EXEC_ARR[@]}" qemu-system-x86_64 \
    -enable-kvm -machine q35 -cpu host -smp "${VM_CPUS}" -m "${VM_MEM_MB}" \
    ${firmware_args[@]+"${firmware_args[@]}"} \
    -drive "file=${ISO},media=cdrom,readonly=on,if=none,id=cd" \
    -device ide-cd,drive=cd,id=cdrom0,bootindex=0 \
    -drive "file=${W}/target.raw,format=raw,if=none,id=nvm,cache=unsafe" \
    "${DISK_DEVICE[@]}" ${other_args[@]+"${other_args[@]}"} ${screen_args[@]+"${screen_args[@]}"} \
    -nic "user,restrict=on,hostfwd=tcp:127.0.0.1:${WEB_PORT}-:443,hostfwd=tcp:127.0.0.1:$((WEB_PORT + 1))-:80" -display none \
    -chardev "socket,id=s0,host=127.0.0.1,port=${SERIAL_PORT},server=on,wait=off" \
    -serial chardev:s0 \
    -qmp "tcp:127.0.0.1:${QMP_PORT},server=on,wait=off" \
    -daemonize -pidfile "${W}/qemu.pid"

# Drive the serial console: wait for a pattern, then type. The transcript goes to LOG.
# The name of the disk in it is that of an NVMe; DISK changes it.
sed "s/nvme0n1/${DISK_NAME}/g" <<'EOF' | python3 - "${SERIAL_PORT}" "${LOG}" "${BOOT_TIMEOUT}" "${PAYLOAD_TARGET}" "${INSTALL}" "${QMP_PORT}" "${SHOT:-}" "${FIRMWARE}" "${WEB_PORT}" "${ENCRYPT}"
import codecs, http.client, json, os, re, socket, ssl, sys, time

port, log_path, boot_timeout, payload = int(sys.argv[1]), sys.argv[2], int(sys.argv[3]), sys.argv[4]
mode = sys.argv[5]
qmp_port, shot, firmware = int(sys.argv[6]), sys.argv[7], sys.argv[8]
web_port = int(sys.argv[9])
encrypt = sys.argv[10] == "1"
cookie = ""
desktop = os.environ["EDITION"] == "desktop"
other_disk = os.environ["OTHER_DISK"] == "1"
# Only the file of answers has these.
extra = {"image": {"enforce_signature_policy": False}, "kernel_args": ["console=ttyS0,115200"]}
if os.environ["SSH_KEY"]:
    extra["root_ssh_authorized_keys"] = [os.environ["SSH_KEY"].strip()]
# What only Desktop asks.
desk = {"user": "tester", "start": os.environ["START"], "keyboard": "us,ua", "timezone": "Europe/Kyiv"} if desktop else {}

def web(method, path, body=None, timeout=60):
    """The page of the installer (DIST-021), as a phone on the network: (status, answer)."""
    global cookie
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE  # made by the installer itself
    c = http.client.HTTPSConnection("127.0.0.1", web_port, timeout=timeout, context=ctx)
    headers = {"Cookie": cookie, "Origin": f"https://127.0.0.1:{web_port}"}
    if body is not None:
        headers["Content-Type"] = "application/json"
    c.request(method, path, None if body is None else json.dumps(body), headers)
    r = c.getresponse()
    data = r.read()
    if r.getheader("Set-Cookie"):
        cookie = r.getheader("Set-Cookie").split(";")[0]
    c.close()
    return r.status, json.loads(data) if data else {}

def web_must(want, what, method, path, body=None):
    code, answer = web(method, path, body)
    if code != want:
        sys.exit(f"FAILED: web: {what}: {code}, expected {want}: {answer}")
    print(f"==> OK web: {what}", flush=True)
    return answer

def web_form(password):
    """The answers of the page with the empty NVMe chosen."""
    m = web_must(200, "disks and ports", "GET", "/api/machine?lang=en")
    found = [d for d in m["disks"] if d["name"] == "nvme0n1"]
    if len(m["disks"]) != 1 + other_disk or not found or not m["blocked"]:
        sys.exit(f"FAILED: web: disks: {m}")
    return {**m["defaults"], **desk, "lang": "en", "disk": found[0]["id"], "password": password, "again": password, "confirm": ""}

def qmp(command, **arguments):
    """One command on the QEMU monitor (QMP); returns its reply."""
    q = socket.create_connection(("127.0.0.1", qmp_port), timeout=10)
    f = q.makefile("rwb")
    f.readline()  # greeting
    for cmd in ({"execute": "qmp_capabilities"}, {"execute": command, "arguments": arguments}):
        f.write(json.dumps(cmd).encode() + b"\n"); f.flush()
        while True:
            reply = json.loads(f.readline())
            if "return" in reply or "error" in reply:
                break
    q.close()
    if "error" in reply:
        sys.exit(f"FAILED: QMP {command}: {reply['error']}")
    return reply["return"]
install = mode in ("1", "tui", "web")
log = open(log_path, "wb")
dec = codecs.getincrementaldecoder("utf-8")("replace")
buf = ""

for _ in range(60):
    try:
        s = socket.create_connection(("127.0.0.1", port), timeout=5)
        break
    except OSError:
        time.sleep(1)
else:
    sys.exit("cannot connect to the serial console")
s.settimeout(1)

def wait(pattern, timeout, what):
    """Read until `pattern` (regex over the decoded text since the last match)."""
    global buf
    rx = re.compile(pattern)
    end = time.time() + timeout
    while time.time() < end:
        m = rx.search(buf)
        if m:
            buf = buf[m.end():]
            print(f"==> OK {what}", flush=True)
            return m
        try:
            data = s.recv(65536)
        except socket.timeout:
            continue
        if not data:
            break
        log.write(data); log.flush()
        buf += dec.decode(data)
    tail = buf[-2000:]
    sys.exit(f"FAILED: {what}: no /{pattern}/ within {timeout}s; last output:\n{tail}")

def send(text):
    time.sleep(0.5)
    s.sendall(text.encode())

def desktop_installed():
    """Desktop after the installation: the user, the groups, the choices, who is on the screen."""
    send("tester\r")
    wait(r"Password:", 60, "Desktop: log-in on the serial console")
    send("smoke-test-pw\r")
    time.sleep(5)
    shows = "plasmashell" if desk["start"] == "desktop" else "kinolune"
    send("for i in $(seq 90); do S=$(loginctl show-seat seat0 -p ActiveSession --value); "
         "[ \"$(loginctl show-session \"$S\" -p Name --value)\" = tester ] && pgrep -x -u tester " + shows + " >/dev/null && break; sleep 2; done; "
         "echo SCR\"\"EEN=$(loginctl show-session \"$S\" -p Name --value)/$(pgrep -xo -u tester " + shows + " | wc -l)\r")
    m = wait(r"SCREEN=(\S*)\r?\n", 240, "Desktop: session on the screen read")
    bad = [] if m.group(1) == "tester/1" else [f"on the screen: {m.group(1)!r}, expected {shows} of tester"]
    send("echo GR\"\"OUPS=$(id -nG); echo CHO\"\"ICES=$(cat ~/.local/state/kinolune-session/boot)"
         "/$(sed -n s/^LayoutList=//p ~/.config/kxkbrc)/$(readlink /etc/localtime)/$(sed -n s/^LANG=//p /etc/locale.conf); "
         "echo VIE\"\"WER=$(getent passwd viewer | wc -l); "
         "echo UPD\"\"ATES=$(echo smoke-test-pw | sudo -S bootc status 2>/dev/null | grep -c alpha-os-desktop:stable)\r")
    groups = wait(r"GROUPS=([^\r\n]*)\r?\n", 30, "Desktop: groups read").group(1).split()
    if not {"wheel", "kinolune"} <= set(groups):
        bad.append(f"groups: {groups}")
    m = wait(r"CHOICES=([^\r\n]*)\r?\n", 30, "Desktop: choices read")
    if m.group(1) != desk["start"] + "/us,ua/../usr/share/zoneinfo/Europe/Kyiv/en_US.UTF-8":
        bad.append(f"choices: {m.group(1)!r}")
    if wait(r"VIEWER=(\d+)\r?\n", 30, "Desktop: users read").group(1) != "0":
        bad.append("the user viewer was created")
    if wait(r"UPDATES=(\d+)\r?\n", 60, "Desktop: source of updates read").group(1) == "0":
        bad.append("it does not follow alpha-os-desktop:stable")
    send("sleep 60; echo MEA\"\"SURED=$(df -B1M --output=used /sysroot | tail -1 | tr -d ' ') MB on the disk, $(free -m | awk 'NR==2 {print $3}') MB of memory\r")
    print("==> " + wait(r"MEASURED=([^\r\n]*)\r?\n", 120, "Desktop: measured at rest").group(1), flush=True)
    if shot:
        time.sleep(20)
        qmp("screendump", filename=shot + ".installed")
    if bad:
        sys.exit("FAILED: Desktop:\n  " + "\n  ".join(bad))
    print("==> OK Desktop: tester is signed in, with the choices of the installer", flush=True)
    send("echo smoke-test-pw | sudo -S systemctl poweroff\r")  # the disk is whole for what comes next
    wait(r"Power down|reboot: ", 180, "Desktop: switched off")

DOWN, ENTER, CTRL_C = "\x1b[B", "\r", "\x03"

if firmware == "bios":
    # GRUB is on the VGA screen only; the kernel and the installer are on the serial line.
    wait(r"Мова / Language / Язык", boot_timeout, "live system booted without UEFI")
    if shot:
        time.sleep(10)
        qmp("screendump", filename=shot)
    send(DOWN)
    wait(r"This computer was started in the old BIOS mode", 30, "first screen says what is wrong")
    send(ENTER)
    wait(r"Leave the installer\?", 30, "Enter offers to power off, not the disks")
    send(DOWN); send(DOWN); send(ENTER)
    wait(r"started in the old BIOS mode", 60, "text menu says it too")
    wait(r"Choose an action \[0-9\]", 30, "text menu")
    send("5\r")
    wait(r"started in the old BIOS mode", 30, "«Install» of the text menu refuses")
    wait(r"Press Enter to go back to the menu", 30, "back to the menu")
    send("\r")
    wait(r"Choose an action \[0-9\]", 30, "text menu again")
    send("6\r")
    time.sleep(2)
    send("printf '%s' '{\"version\":1,\"disk\":{\"path\":\"/dev/nvme0n1\"},\"user\":{\"name\":\"admin\",\"password\":\"smoke-test-pw\"}}' > /root/answers.json; "
         "alpha-installer install --answers /root/answers.json --yes; echo RE\"\"FUSED=$?; "
         "sync; blockdev --flushbufs /dev/nvme0n1; echo FLU\"\"SHED=$?\r")
    wait(r"Kinolune OS needs UEFI", 60, "alpha-installer --yes says why")
    m = wait(r"REFUSED=(\d+)\r?\n", 30, "alpha-installer --yes ended")
    if m.group(1) == "0":
        sys.exit("FAILED: alpha-installer installs without UEFI")
    wait(r"FLUSHED=0\r?\n", 60, "disk flushed")
    sys.exit(0)
wait(r"Install Kinolune OS", 120, "GRUB menu shows 'Install Kinolune OS'")
# The full-screen installer (DIST-006) owns the console: language first, Ukrainian on top.
wait(r"Мова / Language / Язык", boot_timeout, "live system booted to the full-screen installer")
if shot:
    # BUG-033: the VGA console (tty1) shows the same first screen; its picture is
    # checked by eye in the PR (Cyrillic, not transliteration). PPM from QEMU.
    time.sleep(10)
    qmp("screendump", filename=shot)
    print(f"==> OK VGA screen of the first installer screen: {shot}", flush=True)
wait(r"Українська", 30, "language list")
# DIST-021: the first screen says where the page is and its PIN; nothing without the PIN.
m = wait(r"https://10\.0\.2\.\d+[\s\S]*?PIN-код: (\d{3}) (\d{3})", 90, "first screen shows the address and the PIN of the page")
pin = m.group(1) + m.group(2)
c = http.client.HTTPConnection("127.0.0.1", web_port + 1, timeout=60)
c.request("GET", "/", headers={"Host": "10.0.2.15"})
r = c.getresponse()
if r.status != 307 or r.getheader("Location") != "https://10.0.2.15/":
    sys.exit(f"FAILED: web: plain HTTP: {r.status} {r.getheader('Location')}")
web_must(401, "no disks without the PIN", "GET", "/api/machine")
web_must(401, "no installation without the PIN", "POST", "/api/install", {})
web_must(401, "no reboot without the PIN", "POST", "/api/power", {"action": "reboot"})
web_must(401, "a wrong PIN is refused", "POST", "/api/login", {"pin": f"{(int(pin) + 1) % 1000000:06d}"})
web_must(200, "the PIN of the screen lets in", "POST", "/api/login", {"pin": pin})
form = web_form("smoke-test-pw")
if web_must(200, "answers checked", "POST", "/api/check", form)["errors"]:
    sys.exit("FAILED: web: the default answers are refused")
web_must(422, "nothing is erased without the name of the disk", "POST", "/api/install", {**form, "confirm": "sda"})
send(DOWN)
send(ENTER)
wait(r"System disk", 60, "TUI disk screen (English)")
wait(r"/dev/nvme0n1", 30, "TUI offers the NVMe with Windows")
wait(r"/dev/sr0: (optical drive|the installer boots from it)", 30, "TUI explains why the ISO drive is not offered")
# Leave the TUI for the text menu (its fallback), as a user would with Ctrl+C.
send(CTRL_C)
wait(r"Leave the installer\?", 30, "TUI exit dialog")
send(DOWN); send(DOWN); send(DOWN)
send(ENTER)
wait(r"Choose an action \[0-9\]", 60, "text menu (English, language taken from the TUI)")
send("0\r")
wait(r"No installed Kinolune OS was found", 60, "a new password needs an installed system")  # BUG-868
send("\r")
wait(r"Choose an action \[0-9\]", 60, "back in the menu after it")
send("1\r")
m = wait(r"Press Enter to go back to the menu", 120, "disk list printed")
send("\r")
wait(r"Choose an action \[0-9\]", 60, "back in the menu")
send("6\r")
time.sleep(2)
# Markers are typed as O""SR= etc.: the echoed command line never matches the pattern.
send("echo O\"\"SR=$(. /etc/os-release; echo \"$NAME|$VARIANT\"); "
     "echo PAY\"\"LOAD=$(podman images --format '{{.Repository}}:{{.Tag}}' | tr '\\n' ' '); "
     "echo DI\"\"SKS=$(alpha-installer disks --all | tr -s ' ' | tr '\\n' ' '); "
     "echo TT\"\"Y1=$(systemctl is-active alpha-live-installer@tty1.service)/$(systemctl is-active kmsconvt@tty1.service); "
     "echo MD\"\"NS=$(busctl call org.freedesktop.Avahi / org.freedesktop.Avahi.Server GetHostNameFqdn 2>&1); "
     "printf 'SMOKE-%s\\n' done\r")
m = wait(r"OSR=(.*)\r?\n", 60, "os-release read in the live shell")
osr = m.group(1)
m = wait(r"PAYLOAD=(.*)\r?\n", 120, "podman images listed")
images = m.group(1)
m = wait(r"DISKS=(.*)\r?\n", 120, "disks listed")
disks = m.group(1)
m = wait(r"TTY1=(\S*)\r?\n", 30, "tty1 owner read")
tty1 = m.group(1)
m = wait(r"MDNS=(.*)\r?\n", 60, "name of the page read")
if '"kinolune-setup.local"' not in m.group(1):
    sys.exit(f"FAILED: kinolune-setup.local is not told to the network: {m.group(1)}")
wait(r"SMOKE-done", 30, "shell commands finished")
# The monitor console: our installer owns tty1, kmscon (Fedora's VT login) must not.
if tty1 != "active/inactive":
    errors_tty1 = [f"tty1: installer/kmscon state is {tty1!r}, expected 'active/inactive'"]
else:
    errors_tty1 = []
errors = errors_tty1
if not osr.startswith("Kinolune OS|Installer"):
    errors.append(f"live system is not Kinolune OS Installer: {osr!r}")
if payload not in images.split():
    errors.append(f"payload {payload} not in containers-storage: {images!r}")
if "/dev/nvme0n1" not in disks:
    errors.append(f"NVMe target not offered: {disks!r}")
if os.environ["EMPTY"] != "1" and "Windows" not in disks:
    errors.append(f"nobody says that Windows is on the disk: {disks!r}")
if not re.search(r"excluded: (optical|boot-media)", disks):
    errors.append(f"the ISO drive is not excluded: {disks!r}")
# A dry run against the NVMe: answer file validation and the install plan.
send("printf '%s' '{\"version\":1,\"disk\":{\"path\":\"/dev/nvme0n1\"},\"user\":{\"name\":\"admin\",\"password\":\"smoke-test-pw\"}}' > /root/answers.json; "
     "alpha-installer install --answers /root/answers.json --dry-run; echo DRY\"\"RUN=$?\r")
m = wait(r"DRYRUN=(\d+)\r?\n", 120, "installer dry run finished")
if m.group(1) != "0":
    errors.append("alpha-installer --dry-run failed in the live system")
# The same dry run through every screen of the TUI, on this serial console (80x24).
send("alpha-installer tui --dry-run --lang en --action-file /tmp/tui-action; "
     "echo TUI\"\"EXIT=$?:$(cat /tmp/tui-action)\r")
wait(r"Мова / Language / Язык", 60, "TUI started from the shell")
send(ENTER)
wait(r"System disk", 60, "TUI: disk")
send(ENTER)
if desktop:  # one system on the whole disk: no such questions
    encrypt and wait(r"Disk encryption", 30, "TUI: encryption")
else:
    wait(r"Disk layout", 30, "TUI: layout")
    wait(r"\[x\] Keep files on this disk too", 30, "TUI: files go on the same disk")
    send(ENTER); send(ENTER); send(ENTER)
if encrypt:  # one more field: «Encrypt the disk»
    wait(r"\[ \] Encrypt the disk", 30, "TUI: encryption is offered and off")
    send(ENTER)
wait(r"Computer name", 30, "TUI: host name")
send(ENTER)
wait(r"Your account" if desktop else r"Administrator", 30, "TUI: user")
if desktop:
    send("tester")
send(DOWN); send(DOWN); send("smoke-test-pw"); send(DOWN); send("smoke-test-pw"); send(ENTER)
if desktop:
    wait(r"Start, keyboard and time", 30, "TUI: what opens at the start")
    send(ENTER); send(ENTER); send(ENTER)
wait(r"Network", 30, "TUI: network")
send(ENTER); send(ENTER)
wait(r"To start, type the disk name nvme0n1", 30, "TUI: summary asks for the disk name")
send("sda" + ENTER)
wait(r"The name does not match", 30, "TUI: a wrong disk name is refused")
send("\x15nvme0n1" + ENTER)
wait(r"Dry run finished", 120, "TUI: dry run through the installer finished")
send(DOWN); send(DOWN); send(DOWN); send(ENTER)
m = wait(r"TUIEXIT=(\d+):(\w*)\r?\n", 60, "TUI exited")
if m.group(1) != "0" or m.group(2) != "menu":
    errors.append(f"TUI dry run: exit {m.group(1)}, action {m.group(2)!r}")
if errors:
    sys.exit("FAILED:\n  " + "\n  ".join(errors))
print(f"==> live system: {osr}; payload: {images.strip()}", flush=True)
if mode == "tui":
    # Real offline installation through the TUI screens (unsigned test payload: the
    # answer file only pre-fills what the screens do not ask).
    send("printf '%s' '{\"version\":1,\"hostname\":\"kinolune-iso\",\"image\":{\"enforce_signature_policy\":false},"
         "\"kernel_args\":[\"console=ttyS0,115200\"]}' > /root/base.json; "
         "alpha-installer tui --answers /root/base.json --lang en --action-file /tmp/tui-action; "
         "echo TUI\"\"INSTALL=$?:$(cat /tmp/tui-action)\r")
    wait(r"Мова / Language / Язык", 60, "TUI install: started")
    send(ENTER)
    wait(r"System disk", 60, "TUI install: disk")
    send(ENTER)
    wait(r"Disk layout", 30, "TUI install: layout")
    send(" "); send(DOWN); send("\x15" + "20"); send(ENTER); send(ENTER)
    wait(r"Computer name", 30, "TUI install: host name (data partition, 20 GiB system)")
    send(ENTER)
    wait(r"Administrator", 30, "TUI install: user")
    send(DOWN); send(DOWN); send("smoke-test-pw"); send(DOWN); send("smoke-test-pw"); send(ENTER)
    wait(r"Network", 30, "TUI install: network")
    send(ENTER); send(ENTER)
    wait(r"To start, type the disk name nvme0n1", 30, "TUI install: summary")
    send("nvme0n1" + ENTER)
    wait(r"Installing Kinolune OS", 60, "TUI install: progress screen")
    # DIST-034: a line per task with its bar; the copy shows amounts and speed.
    wait(r"Copying the system image", 120, "TUI install: task list")
    wait(r"MB of [0-9.]+ [MG]B, [0-9.]+ [kMG]?B/s", 600, "TUI install: copy amounts and speed")
    wait(r"Kinolune OS is installed", 1800, "TUI install: success screen")
    send(DOWN); send(ENTER)
    wait(r"Save an answer file", 30, "TUI install: save screen")
    send(ENTER)
    wait(r"Saved: /root/kinolune-answers.json", 30, "TUI install: answer file saved")
    send("\x1b"); time.sleep(1); send(DOWN); send(DOWN); send(ENTER)
    m = wait(r"TUIINSTALL=(\d+):(\w*)\r?\n", 60, "TUI install: exited")
    if m.group(1) != "0" or m.group(2) != "menu":
        sys.exit(f"FAILED: TUI install: exit {m.group(1)}, action {m.group(2)!r}")
    # DIST-034: every task moved and finished, the ETA halfway was close.
    send("cat /run/alpha-installer/progress.jsonl; alpha-installer progress; echo PRO\"\"GRESS=$?\r")
    m = wait(r"PROGRESS=(\d+)\r?\n", 60, "progress stream checked")
    if m.group(1) != "0":
        sys.exit("FAILED: progress stream (see alpha-installer progress above)")
    # The saved file carries the yescrypt hash, no clear-text password, and is valid.
    send("echo HA\"\"SH=$(grep -c 'password_hash\": \"\\$y\\$' /root/kinolune-answers.json)"
         ":$(grep -c smoke-test-pw /root/kinolune-answers.json)"
         ":$(alpha-installer install --answers /root/kinolune-answers.json --dry-run >/dev/null 2>&1; echo $?)\r")
    m = wait(r"HASH=(\d+):(\d+):(\d+)\r?\n", 60, "saved answer file checked")
    if m.groups() != ("1", "0", "0"):
        sys.exit(f"FAILED: saved answer file: hash/clear-text/dry-run = {m.groups()}")
    send("systemctl poweroff\r")
elif mode == "web":
    # Real offline installation from a "phone". The page starts again with an answer file
    # for what it does not ask (unsigned test payload, serial console).
    send("printf '%s' '" + json.dumps({"version": 1, **extra}) + "' > /root/base.json; systemctl stop alpha-live-web; "
         "systemd-run --unit=web-test --setenv=HOME=/root alpha-installer web --answers /root/base.json --pin 271828; "
         "sleep 5; echo WEB\"\"TEST=$(systemctl is-active web-test)\r")
    wait(r"WEBTEST=active\r?\n", 60, "web install: page started with an answer file")
    web_must(401, "the old session is gone", "GET", "/api/status")
    web_must(200, "signed in", "POST", "/api/login", {"pin": "271828"})
    form = {**web_form("smoke-test-pw"), "hostname": "kinolune-iso", "data": not desktop, "root_gib": 20, "confirm": "nvme0n1", "encrypt": encrypt}
    if web_must(200, "machine", "GET", "/api/machine?lang=en")["tpm"] != encrypt:
        sys.exit("FAILED: web: the TPM is not seen, or seen without one")
    if not encrypt and "layout" not in web_must(200, "no encryption without a TPM", "POST", "/api/check", {**form, "encrypt": True})["errors"]:
        sys.exit("FAILED: web: encryption is offered without a TPM")
    web_must(202, "installation started", "POST", "/api/install", form)
    web_must(409, "no reboot in the middle", "POST", "/api/power", {"action": "reboot"})
    # The other console cannot install over it.
    send("flock -n /run/alpha-live/install.lock true; echo LO\"\"CK=$?\r")
    wait(r"LOCK=1\r?\n", 30, "web install: the consoles are locked out")
    end, moved, st = time.time() + 1800, 0, {}
    while time.time() < end:
        _, st = web("GET", "/api/status")
        if st["phase"] != "installing":
            break
        copy = next(t for t in st["tasks"] if t["id"] == "copy")
        moved += bool(copy.get("speed")) and 0 < copy["fraction"] < 1
        time.sleep(2)
    if st["phase"] != "done" or moved < 3:
        sys.exit(f"FAILED: web install: {st}, progress of the copy seen {moved} times")
    print(f"==> OK web install finished in {st['elapsed']} s, {st['url']}", flush=True)
    send("alpha-installer progress; echo PRO\"\"GRESS=$?\r")  # every task moved, the time left was close
    if wait(r"PROGRESS=(\d+)\r?\n", 60, "progress stream checked").group(1) != "0":
        sys.exit("FAILED: progress stream (see alpha-installer progress above)")
    key = st.get("recovery_key", "")
    if encrypt != bool(re.fullmatch(r"([cbdefghijklnrtuv]{8}-){7}[cbdefghijklnrtuv]{8}", key)):
        sys.exit("FAILED: web: recovery key")
    if key:
        log.flush()
        if key.encode() in open(log_path, "rb").read() or key in json.dumps({**st, "recovery_key": ""}):
            sys.exit("FAILED: web: the recovery key is in the log")
        print("==> OK web: the recovery key is shown, and only there", flush=True)
    saved = web_must(200, "answer file", "GET", "/api/answers")
    if not saved["user"].get("password_hash", "").startswith("$y$") or "smoke-test-pw" in json.dumps(saved):
        sys.exit("FAILED: web: the answer file has no hash or has the password")
    # The stick is out first, then «Reboot» on the phone (BUG-032).
    qmp("eject", id="cdrom0", force=True)
    print("==> OK installer medium ejected (QMP)", flush=True)
    web_must(202, "reboot", "POST", "/api/power", {"action": "reboot"})
    wait(r"kinolune-iso login:", 600, "rebooted without the medium into the installed system")
    if encrypt:
        print("==> OK the TPM opened the encrypted disk, nobody was asked", flush=True)
    if desktop:
        desktop_installed()
elif install:
    # Real offline installation from the ISO onto the NVMe (unsigned test payload).
    answers = {"version": 1, "disk": {"path": "/dev/nvme0n1", "data_partition": True, "root_size_gib": 20},
               "user": {"name": "admin", "password": "smoke-test-pw"}}
    if desktop:
        answers = {"version": 1, "edition": "desktop", "disk": {"path": "/dev/nvme0n1"}, "language": "en", **desk,
                   "user": {"name": "tester", "password": "smoke-test-pw"}}
    started = time.time()
    send("printf '%s' '" + json.dumps({**answers, "hostname": "kinolune-iso", **extra}) + "' > /root/answers.json; "
         "alpha-installer install --answers /root/answers.json --yes 2>&1 | tail -n 40; echo INST\"\"ALL=${PIPESTATUS[0]}\r")
    m = wait(r"INSTALL=(\d+)\r?\n", 1800, "offline installation from the ISO finished")
    if m.group(1) != "0":
        sys.exit("FAILED: alpha-installer install from the ISO")
    print(f"==> installation took {time.time() - started:.0f} s", flush=True)
    # BUG-032: what a user does after the install: the medium goes out first, then
    # «Reboot». The live system must restart without reading its removed squashfs.
    send(". /usr/libexec/alpha/alpha-live-power.sh; echo PO\"\"WER=$(type -t live_power)\r")
    wait(r"POWER=function\r?\n", 30, "live_power loaded in the shell")
    qmp("eject", id="cdrom0", force=True)
    print("==> OK installer medium ejected (QMP)", flush=True)
    send("live_power reboot\r")
    seen = wait(r"kinolune-iso login:", 600, "rebooted without the medium into the installed system")
    if "SQUASHFS error" in buf or "SQUASHFS error" in open(log_path, "rb").read().decode("utf-8", "replace"):
        sys.exit("FAILED: squashfs errors after the medium was ejected (BUG-032)")
    print("==> OK no squashfs errors after the eject (BUG-032)", flush=True)
    if desktop:
        desktop_installed()
    send("\x04")
else:
    send("exit\r")
    wait(r"Choose an action \[0-9\]", 60, "back in the menu after the shell")
EOF

if [[ "${FIRMWARE}" == bios ]]; then
    vm_stop
    head -c 64M "${W}/target.raw" | sha256sum | cmp - "${W}/target.before" || die "the disk was written to"
    [[ "$(stat -c %b "${W}/target.raw")" == "${blocks_before}" ]] || die "the disk was written to beyond the start"
    log "ISO WITHOUT UEFI TEST PASSED: refused, the disk is untouched (serial transcript: ${LOG})"
    exit 0
fi

if [[ "${OTHER_DISK}" == 1 ]]; then
    vm_stop
    sha256sum < "${W}/other.raw" | cmp - "${W}/other.before" || die "the other disk was written to"
    log "the other disk is as it was, byte for byte"
fi

# INSTALL=1 already booted the installed disk in the same VM (BUG-032 above).
if [[ "${INSTALL}" == tui ]]; then
    for _ in $(seq 1 60); do
        pid="$("${QEMU_EXEC_ARR[@]}" cat "${W}/qemu.pid" 2>/dev/null || echo 0)"
        "${QEMU_EXEC_ARR[@]}" kill -0 "${pid}" 2>/dev/null || break
        sleep 2
    done
    vm_stop
    log "Booting the installed NVMe alone (same OVMF NVRAM)"
    nice -n 10 "${QEMU_EXEC_ARR[@]}" qemu-system-x86_64 \
        -enable-kvm -machine q35 -cpu host -smp "${VM_CPUS}" -m "${VM_MEM_MB}" \
        -drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}" \
        -drive "if=pflash,format=raw,file=${W}/OVMF_VARS.fd" \
        -drive "file=${W}/target.raw,format=raw,if=none,id=nvm,cache=unsafe" \
        "${DISK_DEVICE[@]}" \
        -nic none -display none \
        -chardev "socket,id=s0,host=127.0.0.1,port=${SERIAL_PORT},server=on,wait=off" \
        -serial chardev:s0 \
        -daemonize -pidfile "${W}/qemu.pid"
    python3 - "${SERIAL_PORT}" "${LOG%.log}-installed.log" <<'EOF'
import re, socket, sys, time
port, log_path = int(sys.argv[1]), sys.argv[2]
log = open(log_path, "wb")
for _ in range(60):
    try:
        s = socket.create_connection(("127.0.0.1", port), timeout=5)
        break
    except OSError:
        time.sleep(1)
else:
    sys.exit("cannot connect to the serial console")
s.settimeout(1)
buf, end = b"", time.time() + 600
while time.time() < end:
    try:
        data = s.recv(65536)
    except socket.timeout:
        continue
    if not data:
        break
    log.write(data)
    log.flush()
    buf += data
    text = buf.decode("utf-8", "replace")
    if re.search(r"kinolune-iso login:", text):
        if "Kinolune OS" not in text:
            sys.exit("FAILED: the installed system boots, but its console does not show Kinolune OS")
        print("==> OK installed system booted to 'kinolune-iso login:' (Kinolune OS)", flush=True)
        sys.exit(0)
sys.exit("FAILED: the installed system did not reach the login prompt")
EOF
    log "ISO INSTALL TEST PASSED (serial: ${LOG%.log}-installed.log)"
fi
log "ISO BOOT SMOKE TEST PASSED (serial transcript: ${LOG})"
