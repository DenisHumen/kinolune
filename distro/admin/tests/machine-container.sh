#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The name, the time zone and the language of the computer (DIST-068): the real helper
# behind its socket with its sandbox, under a real systemd with hostnamed and timedated.
#
#   distro/admin/tests/machine-container.sh     # ~1 min after the image is there
#
# ENGINE=docker|podman, NAME, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-machine-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Building alpha-admin-priv"
out="$(mktemp -d)"
mkdir -p "${out}/usr/libexec/alpha" "${out}/etc/systemd/system"
if command -v go >/dev/null; then
    (cd "${DISTRO_DIR}/admin" && CGO_ENABLED=0 go build -o "${out}/usr/libexec/alpha/alpha-admin-priv" ./cmd/alpha-admin-priv)
else
    "${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -v "${out}:/out" -w /src/distro/admin -e CGO_ENABLED=0 \
        docker.io/library/golang:1.27 go build -o /out/usr/libexec/alpha/alpha-admin-priv ./cmd/alpha-admin-priv
fi
cp "${DISTRO_DIR}"/rootfs/usr/lib/systemd/system/alpha-admin-priv{.socket,@.service} "${out}/etc/systemd/system/"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --hostname kinolune --tmpfs /run --tmpfs /tmp \
    "${BASE_IMAGE}" /sbin/init >/dev/null
tar -C "${out}" -c . | "${ENGINE}" exec -i "${NAME}" tar -x --no-same-owner -C /
rm -r "${out}"
tar -C "${DISTRO_DIR}/rootfs" -c usr/lib/sysusers.d usr/lib/tmpfiles.d | "${ENGINE}" exec -i "${NAME}" tar -x --no-same-owner -C /
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
for _ in $(seq 1 60); do
    [[ "$(timeout 60 systemctl is-system-running --wait 2>/dev/null || true)" == @(running|degraded) ]] && break
    sleep 1
done
# The engine mounts a file of its own here; on a machine it is a plain file.
umount /etc/hostname
systemctl stop systemd-hostnamed.service # it has the old mounts
echo kinolune > /etc/hostname
systemd-sysusers 2>/dev/null || true
systemd-tmpfiles --create 2>/dev/null || true
id -u anna >/dev/null 2>&1 || useradd -m -G wheel anna
mkdir -p /var/lib/alpha
echo '{"install_id":"x","language":"ru","hostname":"kinolune"}' > /var/lib/alpha/install.json
systemctl daemon-reload
systemctl start alpha-admin-priv.socket
EOS
log "The helper is up; running checks"
"${ENGINE}" exec -i "${NAME}" python3 - <<'EOF'
import json, os, socket, subprocess, sys

def sh(cmd):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True).stdout.strip()

def fail(msg):
    print("FAIL", msg, sh("journalctl -b --no-pager -n 40 -t alpha-admin-priv -u systemd-hostnamed -u systemd-timedated"))
    sys.exit(1)

def ask(op, **req):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(100)
    s.connect("/run/alpha-admin/priv.sock")
    s.sendall(json.dumps({"op": op, "actor": "anna", **req}).encode() + b"\n")
    data = b""
    while not data.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    return json.loads(data)

r = ask("machine_get")
if r.get("machine", {}).get("hostname") != "kinolune" or r["machine"].get("language") != "ru" or not r["machine"].get("timezone"):
    fail(f"machine_get: {r}")
print("OK the name, the time zone and the language are read")
r = ask("machine_set", machine={"hostname": "attic", "timezone": "America/New_York", "language": "uk"})
m = r.get("machine", {})
if (m.get("hostname"), m.get("timezone"), m.get("language")) != ("attic", "America/New_York", "uk"):
    fail(f"machine_set: {r}")
if sh("hostnamectl hostname") != "attic" or open("/etc/hostname").read().strip() != "attic":
    fail("the system has the old name")
if not os.path.realpath("/etc/localtime").endswith("America/New_York"):
    fail("the clock of the system")
info = json.load(open("/var/lib/alpha/install.json"))
if info != {"install_id": "x", "language": "uk", "hostname": "attic"} or os.stat("/var/lib/alpha/install.json").st_mode & 0o777 != 0o644:
    fail(f"install.json: {info}")
print("OK they are changed, and the rest of install.json stays")
for bad in ({"hostname": "a b"}, {"timezone": "../../etc/passwd"}, {"language": "xx"}):
    if ask("machine_set", machine=bad).get("error") != "bad_request":
        fail(f"taken: {bad}")
if sh("hostnamectl hostname") != "attic":
    fail("a bad request changed the name")
print("OK nonsense is refused")
EOF
log "ALL CHECKS PASSED"
