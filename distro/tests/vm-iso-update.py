#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Readiness of the installer ISO as a stranger gets it (DIST-044), in QEMU.

  distro/tests/vm-iso-update.py --iso kinolune-os.iso --image ghcr.io/…/alpha-os:nightly

The finished ISO is installed under Secure Boot onto an empty 32 GB NVMe beside a SATA disk
with somebody's files. Then the installed system is updated the way its owner would do it,
through alpha-updated:

  real     the public registry and the default channel: does "update" go forward?
  normal   an update, two in a row, a newer one while an older one waits (BUG-380)
  cut      power cut in the middle of the download and at several moments of applying
  net      the network goes away during the download
  full     the system disk is nearly full
  base     with --image-iso: an update to a newer base image, back to the old one, and forward
  older    the tag of the channel goes back to an older build, at night and before a download
  loop     is a version that failed installed again by itself?
  broken   an update whose media server does not start goes back by itself
  manual   rollback by hand
  repeat   six updates in a row, counting the lost ones (BUG-310)

Every step is recorded in OUT/results.json and the run goes on after a failure: the aim is a
list of facts for a decision, the exit code is 1 when anything failed. A power cut is
`kill -9` of QEMU: what the guest did not write yet is lost, but not the cache of a real disk.

Needs docker, qemu-system-x86_64, OVMF with Microsoft keys, /dev/kvm, mkfs.ext4, ssh, and
about 30 GB. The updates are thin layers over --image, nothing is compiled.
"""
import argparse, codecs, hashlib, json, os, re, signal, socket, subprocess, sys, threading, time, traceback

ap = argparse.ArgumentParser()
ap.add_argument("--iso", required=True)
ap.add_argument("--image", default="ghcr.io/denishumen/alpha-os:nightly")
ap.add_argument("--out", default="distro/.work/iso-update")
ap.add_argument("--only", default="", help="comma separated scenario names")
ap.add_argument("--overlay", default="",
                help="this repository: its alpha-updated and distro/rootfs go over --image, to try a fix without a full build")
ap.add_argument("--image-iso", default="",
                help="take the system packed in this ISO instead of --image: what the next release really brings")
ap.add_argument("--old-image", default="ghcr.io/denishumen/alpha-os:45.20261127.1539", help="a build older than --image")
ap.add_argument("--secure-boot", type=int, default=1)
A = ap.parse_args()
OUT = os.path.abspath(A.out)
os.makedirs(OUT, exist_ok=True)
SSH_PORT, SERIAL_PORT, QMP_PORT, REG_PORT, PROXY_PORT = 22722, 22741, 22742, 5071, 5070
REPO = f"localhost:{REG_PORT}/alpha-os"
GUEST_REPO = f"10.0.2.2:{PROXY_PORT}/alpha-os"
NVME, DATA, VARS, KEY = (f"{OUT}/{n}" for n in ("nvme.raw", "data.raw", "vars.fd", "key"))
REG = "kl-iso-update-registry"
RESULTS = []
T0 = time.time()


def log(msg):
    print(f"[{int(time.time() - T0):5d}s] {msg}", flush=True)


def record(name, ok, detail=""):
    RESULTS.append({"check": name, "ok": ok, "detail": str(detail)[:6000], "at": int(time.time() - T0)})
    log(f"{'OK  ' if ok else 'FAIL' if ok is False else 'INFO'} {name} {str(detail)[:400]}")
    with open(f"{OUT}/results.json", "w") as f:
        json.dump(RESULTS, f, indent=1, ensure_ascii=False)


def sh(cmd, check=True, timeout=1800):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, shell=isinstance(cmd, str))
    if check and r.returncode:
        raise RuntimeError(f"{cmd}: {r.returncode}\n{r.stdout[-1500:]}{r.stderr[-1500:]}")
    return r.stdout.strip()


# --- the registry behind a slow line that can be cut ------------------------------------------
class Line:
    """TCP proxy to the registry: counts bytes, limits the speed, can stop passing them."""

    def __init__(self):
        self.rate, self.cut, self.passed = 0, False, 0
        s = socket.create_server(("127.0.0.1", PROXY_PORT))
        threading.Thread(target=self._accept, args=(s,), daemon=True).start()

    def _accept(self, s):
        while True:
            c, _ = s.accept()
            if self.cut:
                c.close()
                continue
            try:
                u = socket.create_connection(("127.0.0.1", REG_PORT))
            except OSError:
                c.close()
                continue
            threading.Thread(target=self._pump, args=(c, u, False), daemon=True).start()
            threading.Thread(target=self._pump, args=(u, c, True), daemon=True).start()

    def _pump(self, a, b, down):
        try:
            while True:
                d = a.recv(65536)
                if not d:
                    break
                while self.cut:
                    time.sleep(0.2)
                b.sendall(d)
                if down:
                    self.passed += len(d)
                    if self.rate:
                        time.sleep(len(d) / self.rate)
        except OSError:
            pass
        for x in (a, b):
            try:
                x.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


LINE = Line()


# --- QEMU --------------------------------------------------------------------------------------
def ovmf():
    sets = [("/usr/share/OVMF/OVMF_CODE_4M.secboot.fd", "/usr/share/OVMF/OVMF_VARS_4M.ms.fd"),
            ("/usr/share/edk2/ovmf/OVMF_CODE.secboot.fd", "/usr/share/edk2/ovmf/OVMF_VARS.secboot.fd")]
    if not A.secure_boot:
        sets = [("/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_VARS_4M.fd")]
    for c, v in sets:
        if os.path.exists(c) and os.path.exists(v):
            return c, v
    sys.exit("no OVMF")


class VM:
    p = None

    def start(self, iso=None):
        code, _ = ovmf()
        cmd = ["qemu-system-x86_64", "-enable-kvm", "-machine", "q35,smm=on", "-cpu", "host",
               "-global", "driver=cfi.pflash01,property=secure,value=on" if A.secure_boot else "ICH9-LPC.disable_s3=1",
               "-smp", os.environ.get("VM_CPUS", "2"), "-m", os.environ.get("VM_MEM_MB", "4096"),
               "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
               "-drive", f"if=pflash,format=raw,file={VARS}",
               "-drive", f"file={NVME},format=raw,if=none,id=nvm,cache=writeback,discard=unmap",
               "-device", "nvme,serial=kinolunetarget,drive=nvm",
               "-drive", f"file={DATA},format=raw,if=none,id=data",
               "-device", "ide-hd,drive=data,serial=somebodysdata,bus=ide.2",
               "-netdev", f"user,id=n0,hostfwd=tcp:127.0.0.1:{SSH_PORT}-:22",
               "-device", "virtio-net-pci,netdev=n0,id=net0",
               "-display", "none", "-serial", f"tcp:127.0.0.1:{SERIAL_PORT},server=on,wait=off",
               "-qmp", f"tcp:127.0.0.1:{QMP_PORT},server=on,wait=off"]
        if iso:
            cmd += ["-drive", f"file={iso},media=cdrom,readonly=on,if=none,id=cd",
                    "-device", "ide-cd,drive=cd,id=cdrom0,bootindex=0,bus=ide.0"]
        self.p = subprocess.Popen(cmd, stderr=open(f"{OUT}/qemu.log", "a"))
        self.buf, self.dec = "", codecs.getincrementaldecoder("utf-8")("replace")
        for _ in range(60):
            try:
                self.s = socket.create_connection(("127.0.0.1", SERIAL_PORT), timeout=5)
                break
            except OSError:
                if self.p.poll() is not None:
                    raise RuntimeError("QEMU ended: " + open(f"{OUT}/qemu.log").read()[-800:])
                time.sleep(1)
        threading.Thread(target=self._read, args=(self.s,), daemon=True).start()

    def _read(self, s):
        s.settimeout(None)
        with open(f"{OUT}/serial.log", "ab") as f:
            while True:
                try:
                    d = s.recv(65536)
                except OSError:
                    return
                if not d:
                    return
                f.write(d)
                f.flush()
                self.buf += self.dec.decode(d)

    def expect(self, rx, timeout, what):
        end = time.time() + timeout
        while time.time() < end:
            m = re.search(rx, self.buf)
            if m:
                self.buf = self.buf[m.end():]
                return m
            time.sleep(0.3)
        raise RuntimeError(f"{what}: no /{rx}/ in {timeout}s; tail:\n{self.buf[-1500:]}")

    def send(self, t):
        time.sleep(0.6)
        self.s.sendall(t.encode())

    def qmp(self, command, **args):
        q = socket.create_connection(("127.0.0.1", QMP_PORT), timeout=10)
        f = q.makefile("rwb")
        f.readline()
        for c in ({"execute": "qmp_capabilities"}, {"execute": command, "arguments": args}):
            f.write(json.dumps(c).encode() + b"\n")
            f.flush()
            while "event" in (r := json.loads(f.readline())):
                pass
        q.close()
        return r

    def power_cut(self):
        self.p.send_signal(signal.SIGKILL)
        self.p.wait()

    def off(self):
        """An orderly power off."""
        ssh("systemctl poweroff", check=False)
        try:
            self.p.wait(240)
        except subprocess.TimeoutExpired:
            record("orderly power off within 240 s", False)
            self.power_cut()


V = VM()


def ssh(cmd, check=True, timeout=600):
    base = ["ssh", "-i", KEY, "-p", str(SSH_PORT), "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=5", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=3", "root@127.0.0.1", cmd]
    return sh(base, check, timeout)


def up(limit=600):
    """Wait for a finished start; returns (version, healthy)."""
    end = time.time() + limit
    while time.time() < end:
        try:
            ssh("true", timeout=15)
            break
        except (RuntimeError, subprocess.TimeoutExpired):
            time.sleep(3)
    else:
        raise RuntimeError(f"no SSH in {limit}s; serial tail:\n{V.buf[-1500:]}")
    ssh("systemctl is-system-running --wait", check=False, timeout=400)
    return version(), ssh("systemctl is-active greenboot-healthcheck.service", check=False) == "active"


def version():
    return ssh('sed -n "s/^ALPHA_OS_VERSION=//p" /usr/share/alpha/version')


def boot_id():
    try:
        return ssh("cat /proc/sys/kernel/random/boot_id", timeout=15)
    except (RuntimeError, subprocess.TimeoutExpired):
        return ""


def wait_reboot(old, limit=900):
    end = time.time() + limit
    while time.time() < end:
        b = boot_id()
        if b and b != old:
            return up()
        time.sleep(3)
    raise RuntimeError("the machine did not restart")


def api(method, path, body=None):
    d = f"--data '{json.dumps(body)}'" if body is not None else ""
    out = ssh(f"curl -sS -X {method} {d} --unix-socket /run/alpha-updated/api.sock http://localhost{path}", check=False)
    try:
        return json.loads(out)
    except ValueError:
        return {"raw": out}


def idle(limit=900):
    """Wait until the agent has finished its operation; returns the status."""
    end = time.time() + limit
    st = {}
    while time.time() < end:
        st = api("GET", "/v1/status")
        if "update" in st and not st["update"].get("operation"):
            return st
        time.sleep(2)
    return st


def agent(path, body=None):
    for _ in range(40):
        r = api("POST", path, body)
        if "busy" not in json.dumps(r) and "raw" not in r:
            return r
        time.sleep(3)
    return r


def shas():
    return ssh("sha256sum /var/home/admin/keep.bin /var/lib/alpha-media/keep.bin /var/srv/keep.bin 2>&1 | cut -c1-64 | tr '\\n' ' '")


# --- images -----------------------------------------------------------------------------------
N = 0


def overlay():
    """--image with the files of the working tree: the update agent, the units and scripts."""
    d = f"{OUT}/overlay"
    sh(f"mkdir -p {d}")
    distro = os.path.join(os.path.abspath(A.overlay), "distro")
    sh(["docker", "build", "-q", "-t", "kl-iso-update-agent", "--target", "updated-build", "-f", f"{distro}/Containerfile", distro], timeout=3600)
    sh(f"cp -r {distro}/rootfs {d}/")
    with open(f"{d}/Containerfile", "w") as f:
        f.write(f"FROM {A.image}\nCOPY rootfs/ /\nCOPY --from=kl-iso-update-agent /out/alpha-updated /usr/libexec/alpha/alpha-updated\n"
                "RUN chmod 0755 /usr/libexec/alpha/* && systemctl mask boot.automount && "
                "{ ! [ -e /usr/share/alpha/selinux/kinolune-passwd.cil ] || semodule -n -i /usr/share/alpha/selinux/*.cil; }\n")
    sh(["docker", "build", "-q", "-t", "kl-iso-update-overlay", "-f", f"{d}/Containerfile", d])
    A.image = "kl-iso-update-overlay"
    record("fact: the image under test has the files of the working tree", None, A.overlay)


def packed(iso):
    """The OS image inside an installer ISO, as the image under test. Its live root is read
    with the tools of --image: the host needs neither a zstd squashfs driver nor a new podman."""
    work = f"{OUT}/packed"
    sh(f"mkdir -p {work}")
    store = "/w/live/var/lib/containers/storage"
    sh(["docker", "run", "--rm", "--privileged", "--network", "host", "-v", f"{os.path.abspath(iso)}:/x.iso:ro", "-v", f"{work}:/w",
        "--entrypoint", "bash", A.image, "-euc",
        "mkdir -p /m && mount -o loop,ro /x.iso /m && "
        "unsquashfs -q -n -d /w/live /m/LiveOS/squashfs.img var/lib/containers/storage >/dev/null && "
        f"podman --root {store} --runroot /run/rr --storage-driver overlay push -q --tls-verify=false "
        f"ghcr.io/denishumen/alpha-os:stable docker://127.0.0.1:{REG_PORT}/alpha-os:packed; rm -rf /w/live"], timeout=3600)
    A.image = f"localhost:{REG_PORT}/alpha-os:packed"
    sh(["docker", "pull", "-q", A.image], timeout=1800)
    record("fact: the image under test is the system of this ISO", None, os.path.basename(iso))


def publish(kind="small"):
    """The next version under the tag the machine follows. kind: small, big (300 MB), broken."""
    global N
    N += 1
    # One version, another build: as every image from main between two releases (BUG-428).
    v = f"0.9.0+45.20270101.{N}-{kind}"
    d = f"{OUT}/ctx"
    os.makedirs(d, exist_ok=True)
    lines = [f"FROM {A.image}", f"RUN sed -i 's/^ALPHA_OS_VERSION=.*/ALPHA_OS_VERSION={v}/' /usr/share/alpha/version",
             f"RUN /usr/libexec/alpha/alpha-branding {v}"]
    if kind == "big":
        lines.append(f"RUN head -c 300M /dev/urandom > /usr/share/alpha/ballast-{N}")
    if kind == "broken":
        lines.append("RUN mkdir -p /usr/lib/systemd/system/alpha-media.service.d && printf '[Service]\\nExecStart=\\nExecStart=/usr/bin/false\\n'"
                     " > /usr/lib/systemd/system/alpha-media.service.d/99-broken.conf")
    lines.append(f"LABEL org.opencontainers.image.version={v}")
    with open(f"{d}/Containerfile", "w") as f:
        f.write("\n".join(lines) + "\n")
    sh(["docker", "build", "-q", "-t", f"{REPO}:stable", "-f", f"{d}/Containerfile", d])
    sh(["docker", "push", "-q", f"{REPO}:stable"])
    log(f"published {v}")
    return v


def boot_menu():
    """Two builds of one version can be told apart, and nothing is said twice (BUG-428)."""
    titles = ssh("grep -h ^title /boot/loader/entries/*.conf").splitlines()
    v = version()
    kargs = [w for w in ssh("cat /proc/cmdline").split() if w.startswith("kinolune.build=")]
    record("one build among the kernel arguments, the running one", kargs == [f"kinolune.build={v}"], kargs)
    record("the boot menu names every system once and tells them apart",
           len(titles) == 2 and any(t.count(v) == 1 for t in titles) and len({t.split(" (ostree")[0] for t in titles}) == 2
           and all(t.count("0.9.0") < 2 for t in titles), titles)


def apply_and_wait():
    b = boot_id()
    r = agent("/v1/update/apply", {"when": "now"})
    try:
        return wait_reboot(b)
    except RuntimeError as e:
        raise RuntimeError(f"{e}; apply said {r}; status {api('GET', '/v1/status')}; "
                           + ssh("journalctl -b -u alpha-updated -o cat | tail -15", check=False))


def update_to(want, name):
    agent("/v1/update/check")
    idle()
    v, h = apply_and_wait()
    record(name, v == want and h and shas() == KEEP, f"booted {v}, wanted {want}, healthy {h}, files kept {shas() == KEEP}")
    return v == want


# --- steps ------------------------------------------------------------------------------------
def prepare():
    sh(f"rm -f {KEY} {KEY}.pub && ssh-keygen -q -t ed25519 -N '' -C iso-update -f {KEY}")
    sh(["cp", ovmf()[1], VARS])
    sh(f"rm -f {NVME} {DATA}; truncate -s 32G {NVME}; truncate -s 4G {DATA}; rm -rf {OUT}/files; mkdir -p {OUT}/files")
    for i in range(5):
        with open(f"{OUT}/files/film-{i}.bin", "wb") as f:
            f.write(os.urandom(40 << 20))
    sh(f"echo 'label: gpt\nstart=2048, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=family' | sfdisk -q {DATA}")
    sh(f"mkfs.ext4 -q -F -L family -d {OUT}/files -E offset=1048576 {DATA} 4000000k")
    sh(f"docker rm -fv {REG}", check=False)
    sh(f"docker run -d --name {REG} -p 127.0.0.1:{REG_PORT}:5000 docker.io/library/registry:2")
    sh(["docker", "pull", "-q", A.image])
    if A.image_iso:
        packed(A.image_iso)
    if A.overlay:
        overlay()


def disk_sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while b := f.read(1 << 22):
            h.update(b)
    return h.hexdigest()


def install():
    record("fact: iso sha256", None, disk_sha(A.iso))
    before = disk_sha(DATA)
    V.start(A.iso)
    V.expect(r"Install Kinolune OS", 180, "GRUB menu")
    V.expect(r"Мова / Language / Язык", 600, "installer")
    record("ISO boots to the installer" + (" with Secure Boot" if A.secure_boot else ""), True)
    V.expect(r"Українська", 30, "languages")
    V.send("\x1b[B"), V.send("\r")
    V.expect(r"System disk", 60, "disk screen")
    V.send("\x03")
    V.expect(r"Leave the installer\?", 30, "exit dialog")
    V.send("\x1b[B"), V.send("\r")
    V.expect(r"Choose an action \[1-9\]", 60, "menu")
    V.send("6\r")
    time.sleep(2)
    answers = {"version": 1, "disk": {"path": "/dev/nvme0n1"}, "hostname": "kinolune-iso",
               "user": {"name": "admin", "password": "smoke-test-pw"},
               "root_ssh_authorized_keys": [open(f"{KEY}.pub").read().strip()],
               "kernel_args": ["console=ttyS0,115200"]}
    # Short lines: a serial console swallows long ones.
    raw = json.dumps(answers)
    V.send("stty -echo; : > /root/a.json\r")
    for i in range(0, len(raw), 200):
        V.send(f"printf '%s' '{raw[i:i + 200]}' >> /root/a.json\r")
    V.send("echo SE\"\"CURE=$(mokutil --sb-state 2>&1 | head -1); alpha-installer disks --all | tr -s ' '; echo DI\"\"SKS\r")
    m = V.expect(r"SECURE=(.*)\r?\n", 60, "Secure Boot state")
    record("Secure Boot state in the live system", None, m.group(1))
    V.expect(r"DISKS", 60, "disks")
    t = time.time()
    V.send("alpha-installer install --answers /root/a.json --yes 2>&1 | tail -n 40; echo INST\"\"ALL=${PIPESTATUS[0]}\r")
    m = V.expect(r"INSTALL=(\d+)\r?\n", 2400, "installation")
    record("install from the ISO to an empty 32 GB disk, no network needed", m.group(1) == "0", f"{int(time.time() - t)} s")
    if m.group(1) != "0":
        raise RuntimeError(V.buf[-1500:])
    V.send("systemctl poweroff\r")
    try:
        V.p.wait(180)
    except subprocess.TimeoutExpired:
        V.power_cut()
    after = disk_sha(DATA)
    record("the second disk with files is byte for byte the same after the install", before == after, f"{before[:12]} {after[:12]}")


KEEP = ""


def first_start():
    global KEEP
    V.start()
    v, h = up()
    record("first start, health checks", h, v)
    ssh("for f in /var/home/admin/keep.bin /var/lib/alpha-media/keep.bin /var/srv/keep.bin; do mkdir -p $(dirname $f); head -c 20M /dev/urandom > $f; done; sync")
    KEEP = shas()
    facts = {
        "failed units": "systemctl --failed --no-legend --plain",
        "media server": "curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:8487/health",
        "admin page": "ss -Hltn | awk '{print $4}' | tr '\\n' ' '",
        "listening": "ss -Hltunp | awk '{print $1,$5,$7}' | sort -u",
        "firewall": "firewall-cmd --get-default-zone; firewall-cmd --list-all",
        "accounts with a password or none": "awk -F: '$2==\"\"{print $1\" EMPTY\"} $2 ~ /^\\$/{print $1\" set\"}' /etc/shadow",
        "sshd": "sshd -T | grep -E 'permitroot|passwordauth|permitempty'",
        "secure boot": "mokutil --sb-state; bootctl status 2>/dev/null | head -8",
        "origin": "bootc status --format=json | python3 -c 'import json,sys;print(json.load(sys.stdin)[\"spec\"])'",
        "boot.automount (BUG-310)": "systemctl is-active boot.automount; systemctl status boot.automount --no-pager | head -6; findmnt /boot; findmnt /boot/efi",
        "signature policy": "cat /usr/share/alpha/version; cat /etc/containers/policy.json; ls /usr/share/alpha/keys",
        "agent settings": "curl -sS --unix-socket /run/alpha-updated/api.sock http://localhost/v1/settings",
        "disk": "df -h /sysroot /var /boot; lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS",
        "licences": "ls /usr/share/licenses | wc -l; ls /usr/share/licenses | grep -iE 'kinolune|kernel|bash|samba'; ls /usr/share/licenses/kinolune* /usr/share/doc/kinolune* 2>&1 | head; grep -rliE 'source code|written offer' /usr/share/alpha /usr/share/kinolune-os 2>/dev/null",
        "GPL packages": "rpm -qa --qf '%{LICENSE}\\n' | grep -c GPL; rpm -qa | wc -l; rpm -qa | grep -iE 'fedora|cockpit|firmware'",
        "os-release": "cat /etc/os-release",
    }
    for k, c in facts.items():
        record("fact: " + k, None, ssh(c, check=False))
    record("shares answer", "disk" in ssh("smbclient -L 127.0.0.1 -N 2>&1 || (command -v smbclient; ss -Hltn sport = :445)", check=False).lower() or
           "445" in ssh("ss -Hltn sport = :445"), "")
    ssh("systemctl reboot", check=False)
    time.sleep(5)
    v2, h2 = up()
    record("restart", h2 and v2 == v and shas() == KEEP, v2)


def real():
    """What a stranger's machine does by itself on its first nights, on the public channel.
    Forward or nowhere: a channel that is behind the ISO must not take the system back."""
    v0 = version()
    agent("/v1/update/check")
    st = idle().get("update") or {}
    record("fact: what the default channel offers", None, f"installed {v0}; available {st.get('available')}; older {st.get('older')}")
    seen = by_itself(1200)
    st = idle().get("update") or {}
    if len(seen) == 1:
        # An offer that was not taken in 20 minutes is a failure as well.
        record("the automatic update goes forward, not back", st.get("state") == "up-to-date",
               f"stayed on {v0}, state {st.get('state')}, the channel is older: {bool(st.get('older'))}, {json.dumps(st)[:500]}")
    else:
        ts = ssh("bootc status --format=json | python3 -c 'import json,sys;s=json.load(sys.stdin)[\"status\"];print([(k,s[k][\"image\"][\"version\"],s[k][\"image\"][\"timestamp\"]) for k in (\"booted\",\"rollback\") if s.get(k)])'")
        dates = re.findall(r"20\d\d-\d\d-\d\dT[\d:]+", ts)
        record("the automatic update goes forward, not back", len(dates) == 2 and dates[0] >= dates[1], f"seen {seen}; {ts}")
    v, h = up()
    media = ssh("curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:8487/health", check=False)
    record("the media server works after the first nights", h and media == "200", f"{v}, healthy {h}, /health {media}")
    record("files kept after it", shas() == KEEP, "")
    signatures()


def enforced():
    """The image was built with the key of the project: only signed updates are accepted."""
    return "ALPHA_SIGNATURE_POLICY=enforce" in ssh("cat /usr/share/alpha/version")


def signatures():
    """On the public registry, where our images are signed: the installed system watches the
    signature, and refuses an image of ours from the days before there was a key."""
    if not enforced():
        record("fact: this image has no key, updates are not checked", None, "")
        return
    sig = ssh("bootc status --format=json | python3 -c 'import json,sys;print(json.load(sys.stdin)[\"spec\"][\"image\"].get(\"signature\"))'")
    record("the installed system accepts only signed updates", "containerPolicy" in sig, sig)
    before = ssh("bootc status --format=json | python3 -c 'import json,sys;print(json.load(sys.stdin)[\"spec\"][\"image\"][\"image\"])'")
    out = ssh(f"bootc switch --enforce-container-sigpolicy {A.old_image} 2>&1 | tail -4; echo rc=${{PIPESTATUS[0]}}", timeout=1200)
    record("an unsigned image is refused", "rc=0" not in out and "signature" in out.lower(), out)
    after = ssh("bootc status --format=json | python3 -c 'import json,sys;print(json.load(sys.stdin)[\"spec\"][\"image\"][\"image\"])'")
    record("the channel stays after the refusal", before == after, f"{before} -> {after}")


def to_local():
    v = publish()
    if enforced():
        # The registry of this test has no signatures: an exception in this machine alone. That
        # signed updates are checked is seen on the public one, in real().
        ssh("""python3 -c 'import json
p = "/etc/containers/policy.json"
j = json.load(open(p))
j["transports"].setdefault("docker", {})["10.0.2.2:%d"] = [{"type": "insecureAcceptAnything"}]
json.dump(j, open(p, "w"), indent=1)'""" % PROXY_PORT)
    ssh(f"mkdir -p /etc/containers/registries.conf.d; printf '[[registry]]\\nlocation = \"10.0.2.2:{PROXY_PORT}\"\\ninsecure = true\\n' > /etc/containers/registries.conf.d/50-test.conf")
    api("PUT", "/v1/settings", {"auto": "off"})
    idle()
    ssh(f"bootc switch {GUEST_REPO}:stable 2>&1 | tail -5", timeout=2400)
    b = boot_id()
    ssh("systemctl reboot", check=False)
    got, h = wait_reboot(b)
    record("moved to the test registry", got == v and h, got)
    if got != v:
        raise RuntimeError("the test registry is not in use, the rest makes no sense")


def base():
    """The installed system moved to another base image; then a rollback over it and forward."""
    q = "rpm -q bootupd kernel-core greenboot; systemctl --failed --no-legend --plain"
    new = version()
    failed = ssh("systemctl --failed --no-legend --plain", check=False)
    record("no failed units on the new base", not failed, ssh(q, check=False))
    b = boot_id()
    agent("/v1/rollback", {"reboot": True})
    v, h = wait_reboot(b)
    record("back over the change of the base", v != new and h and shas() == KEEP, f"{new} -> {v}, healthy {h}")
    record("fact: units on the old base after it", None, ssh(q, check=False))
    b = boot_id()
    agent("/v1/rollback", {"reboot": True})
    v, h = wait_reboot(b)
    failed = ssh("systemctl --failed --no-legend --plain", check=False)
    record("forward again to the new base", v == new and h and not failed and shas() == KEEP, f"{v}, healthy {h}, failed units: {failed or 'none'}")


def normal():
    update_to(publish(), "normal update")
    update_to(publish(), "a second update right after")
    a = publish()
    agent("/v1/update/check"), idle()
    agent("/v1/update/download"), idle()
    c = publish()
    agent("/v1/update/check")
    st = idle()
    record("fact: bootc while one waits and a newer one is out", None, bootc_status())
    record("fact: BUG-380, older one waits, newer one published", None, f"waiting {a}, newest {c}: {json.dumps(st.get('update'))[:700]}")
    v, h = apply_and_wait()
    record("BUG-380: the newest is installed", v == c, f"booted {v}, newest {c}, healthy {h}")
    if v != c:
        update_to(c, "the newest one at the next try")
    boot_menu()


def start_download():
    base = LINE.passed
    agent("/v1/update/check"), idle()
    agent("/v1/update/download")
    for _ in range(300):
        if LINE.passed - base > 90 << 20:
            return
        time.sleep(1)
    raise RuntimeError(f"the download did not start: {LINE.passed - base} bytes; {api('GET', '/v1/status')}")


def cut():
    old, want = version(), publish("big")
    LINE.rate = 8 << 20
    start_download()
    V.power_cut()
    LINE.rate = 0
    V.start()
    v, h = up()
    record("power cut in the middle of the download: the old version starts", v == old and h and shas() == KEEP, v)
    update_to(want, "the same update after that power cut")
    for delay in (0.5, 2, 6, 9, 11, 13, 16, 20):
        old, want = version(), publish()
        agent("/v1/update/check"), idle()
        agent("/v1/update/download"), idle()
        agent("/v1/update/apply", {"when": "now"})
        time.sleep(delay)
        V.power_cut()
        V.start()
        v, h = up()  # no SSH in ten minutes: the exception ends the scenario as failed
        record(f"power cut {delay} s into applying: the system starts", v in (old, want) and h and shas() == KEEP, f"{old} -> {want}: booted {v}, healthy {h}")
        if idle().get("rollback_queued"):
            stuck(delay, old, want)
        if version() != want:
            update_to(want, f"the update again after the cut at {delay} s")


def stuck(delay, old, want):
    """The cut hit the switch of the boot entries: the agent takes it for a queued rollback."""
    r = agent("/v1/update/apply", {"when": "now"})
    st = idle()
    record(f"fact: boot entries after the cut at {delay} s", None, ssh("ostree admin status; ls -l /boot/ /boot/loader/entries; grep -H ostree= /boot/loader/entries/*", check=False))
    record(f"after the cut at {delay} s the update can be asked for again", "rollback-queued" not in json.dumps(st.get("update", {}).get("last_error")),
           f"{json.dumps(r)[:200]} {json.dumps(st.get('update', {}).get('last_error'))}")
    ssh("head -c 1M /dev/urandom > /var/srv/written-after-the-cut; sync")
    b = boot_id()
    ssh("systemctl reboot", check=False)
    v, h = wait_reboot(b)
    record(f"a plain restart after the cut at {delay} s boots the current or the new version", h and v in (old, want),
           f"{old} -> {want}: booted {v}, healthy {h}, still queued {idle().get('rollback_queued')}")
    late = ssh("test -s /var/srv/written-after-the-cut && echo ok; rm -f /var/srv/written-after-the-cut", check=False)
    record(f"after the cut at {delay} s and a restart all files are there, the late ones too", shas() == KEEP and late == "ok", f"late file: {late or 'gone'}")


def net():
    old, want = version(), publish("big")
    LINE.rate = 8 << 20
    start_download()
    V.qmp("set_link", name="net0", up=False)
    LINE.cut = True
    time.sleep(120)
    V.qmp("set_link", name="net0", up=True)
    LINE.cut, LINE.rate = False, 0
    time.sleep(15)
    st = idle(1200)
    record("fact: after two minutes without the network", None, f"still {version()}: {json.dumps(st)[:900]}")
    record("the system is fine after the lost network", version() == old and shas() == KEEP, "")
    update_to(want, "the update after the lost network")


def full():
    old, want = version(), publish("big")
    ssh("avail=$(df --output=avail -B1M /var | tail -1); fallocate -l $((avail-200))M /var/filler; df -h /var; sync", check=False)
    agent("/v1/update/check"), idle()
    agent("/v1/update/download")
    st = idle(1200)
    record("fact: update with 200 MB left", None, json.dumps(st)[:1200])
    record("the system works with a nearly full disk", version() == old and shas() == KEEP,
           ssh("systemctl --failed --no-legend --plain; df -h /var | tail -1", check=False))
    b = boot_id()
    ssh("systemctl reboot", check=False)
    v, h = wait_reboot(b)
    record("restart with a nearly full disk", v == old and h, f"{v} healthy {h}")
    ssh("rm -f /var/filler; sync")
    update_to(want, "the update after making room")


def broken():
    old, bad = version(), publish("broken")
    agent("/v1/update/check"), idle()
    agent("/v1/update/apply", {"when": "now"})
    t, seen = time.time(), set()
    ok = False
    time.sleep(40)
    while time.time() - t < 2400:
        try:
            v = version()
            seen.add(v)
            if v == old and bad in seen or (v == old and ssh("ls /var/lib/alpha/failed-updates 2>/dev/null", check=False)):
                v, h = up()
                ok = v == old and h
                break
        except (RuntimeError, subprocess.TimeoutExpired):
            pass
        time.sleep(5)
    record("a broken update goes back by itself, files kept", ok and shas() == KEEP, f"{int(time.time() - t)} s, seen {seen}")
    record("fact: status after it", None, json.dumps(api("GET", "/v1/status"))[:900])
    update_to(publish(), "a good update after the broken one")


def bootc_status():
    return ssh("bootc status --format=json", check=False)


def by_itself(seconds):
    """Automatic updates with an open window; which versions ran in that time."""
    api("PUT", "/v1/settings", {"auto": "install", "window": "00:00-23:59"})
    agent("/v1/update/check")
    seen, end = [version()], time.time() + seconds
    while time.time() < end:
        try:
            v = version()
            if v and v != seen[-1]:
                seen.append(v)
        except (RuntimeError, subprocess.TimeoutExpired):
            pass
        time.sleep(4)
    api("PUT", "/v1/settings", {"auto": "off"})
    return seen


def older():
    """The tag moves to a build older than the running one (BUG-387)."""
    old = version()
    sh(["docker", "pull", "-q", A.old_image])
    sh(["docker", "tag", A.old_image, f"{REPO}:stable"])
    sh(["docker", "push", "-q", f"{REPO}:stable"])
    seen = by_itself(480)
    st = idle()
    record("an older build in the channel is not installed by itself", seen == [old], f"seen {seen}")
    record("the status says that the channel is older", bool((st.get("update") or {}).get("older")), json.dumps(st.get("update"))[:700])
    r = agent("/v1/update/apply", {"when": "now"})
    st = idle()
    b = boot_id()
    ssh("systemctl reboot", check=False)
    v, h = wait_reboot(b)
    record("neither «update now» nor a restart goes back", v == old and h and shas() == KEEP,
           f"{json.dumps(r)[:150]} {json.dumps((st.get('update') or {}).get('last_error'))}; booted {v}")
    update_to(publish(), "a newer version after the older one")


def loop():
    """A broken version came back by itself. With automatic updates on, is it tried again?"""
    old, bad = version(), publish("broken")
    seen = by_itself(2100)
    record("a version that failed is not installed again by itself", seen.count(bad) == 1 and seen[-1] == old, f"seen {seen}")
    record("fact: bootc after the failed version", None, bootc_status())
    good = publish()
    seen = by_itself(480)
    record("the version after the failed one is installed by itself", seen[-1] == good, f"seen {seen}, wanted {good}")
    record("fact: bootc after the version that followed", None, bootc_status())


def manual():
    old, want = version(), publish()
    update_to(want, "an update to roll back from")
    b = boot_id()
    r = agent("/v1/rollback", {"reboot": True})
    v, h = wait_reboot(b)
    record("rollback by hand", v == old and h and shas() == KEEP, f"{want} -> {v}, {json.dumps(r)[:200]}")


def repeat():
    lost = []
    for i in range(6):
        want = publish()
        agent("/v1/update/check"), idle()
        v, h = apply_and_wait()
        if v != want or not h:
            lost.append((want, v, h, ssh("journalctl -b -1 -u ostree-finalize-staged -o cat | tail -5", check=False)))
    record("six updates in a row, none lost (BUG-310)", not lost and shas() == KEEP, lost)
    record("fact: finalize messages", None, ssh("journalctl -u ostree-finalize-staged -o cat --no-pager | sort | uniq -c | tail -12", check=False))


def data_disk():
    V.off()
    r = subprocess.run(f"mkdir -p {OUT}/mnt && for i in 0 1 2 3 4; do debugfs -R \"dump /film-$i.bin {OUT}/mnt/$i\" '{DATA}?offset=1048576' 2>/dev/null; cmp {OUT}/mnt/$i {OUT}/files/film-$i.bin || exit 1; done",
                       shell=True, capture_output=True, text=True)
    record("the files on the second disk are intact at the end", r.returncode == 0, r.stdout + r.stderr)


STEPS = [("real", real), ("local", to_local), ("base", base), ("normal", normal), ("older", older), ("cut", cut), ("net", net), ("full", full),
         ("broken", broken), ("loop", loop), ("manual", manual), ("repeat", repeat)]


def main():
    prepare()
    install()
    first_start()
    only = set(filter(None, A.only.split(",")))
    for name, f in STEPS:
        if only and name not in only and name != "local":
            continue
        log(f"--- {name}")
        try:
            f()
        except Exception as e:
            record(f"scenario {name} finished", False, traceback.format_exc()[-1400:])
            LINE.cut, LINE.rate = False, 0
            if name == "local":
                break
            try:  # the next scenario needs a running machine
                if not boot_id():
                    if V.p.poll() is None:
                        V.power_cut()
                    V.start()
                    up()
            except Exception as e2:
                record("the machine is alive after it", False, e2)
                break
    data_disk()


try:
    main()
except Exception:
    record("the run finished", False, traceback.format_exc()[-1400:])
finally:
    if V.p and V.p.poll() is None:
        V.p.kill()
    sh(f"docker rm -fv {REG}", check=False)
bad = [r for r in RESULTS if r["ok"] is False]
log(f"{len([r for r in RESULTS if r['ok']])} passed, {len(bad)} failed")
sys.exit(1 if bad else 0)
