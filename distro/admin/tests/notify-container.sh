#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A notice goes out of the machine (DIST-073): the units of the image under a real systemd,
# a stand-in for ntfy on localhost, and the test notice of the page. Letters are tried by
# `cargo test -p alpha-notify`.
#
#   distro/admin/tests/notify-container.sh     # ~1 min after the image is there
#
# ENGINE=docker|podman, NAME, KEEP=1 leaves the container, ALPHA_NOTIFY=the built program.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-notify-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Building alpha-notify"
out="$(mktemp -d)"
mkdir -p "${out}/etc/systemd/system"
notify_binary "${out}/usr/libexec/alpha/alpha-notify"
if command -v go >/dev/null; then
    (cd "${DISTRO_DIR}/admin" && CGO_ENABLED=0 go build -o "${out}/usr/libexec/alpha/alpha-admin-priv" ./cmd/alpha-admin-priv)
else
    "${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -v "${out}:/out" -w /src/distro/admin -e CGO_ENABLED=0 \
        docker.io/library/golang:1.27 go build -o /out/usr/libexec/alpha/alpha-admin-priv ./cmd/alpha-admin-priv
fi
cp "${DISTRO_DIR}"/rootfs/usr/lib/systemd/system/{kinolune-notify.{service,path,timer},alpha-notify.service,alpha-admin-backup{.socket,@.service}} "${out}/etc/systemd/system/"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp \
    "${BASE_IMAGE}" /sbin/init >/dev/null
tar -C "${out}" -c . | "${ENGINE}" exec -i "${NAME}" tar -x --no-same-owner -C /
rm -r "${out}"
tar -C "${DISTRO_DIR}/rootfs" -c usr/lib/sysusers.d | "${ENGINE}" exec -i "${NAME}" tar -x --no-same-owner -C /
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
for _ in $(seq 1 60); do # on a busy machine systemd does not answer at once
    [[ "$(timeout 60 systemctl is-system-running --wait 2>/dev/null || true)" == @(running|degraded) ]] && break
    sleep 1
done
systemd-sysusers 2>/dev/null || true
fail() { echo "FAIL: $*"; cat /tmp/got 2>/dev/null || true; journalctl --no-pager -u kinolune-notify -u alpha-notify | tail -20; exit 1; }
cat > /tmp/ntfy.py <<'EOF'
import http.server, os
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        down = os.path.exists("/tmp/down")
        if not down:
            open("/tmp/got", "a").write(self.path + " " + self.headers["Title"] + " " + self.headers["Priority"] + "\n")
        self.send_response(503 if down else 200); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 8123), H).serve_forever()
EOF
systemd-run -q --unit=ntfy python3 /tmp/ntfy.py
for _ in $(seq 1 60); do (: < /dev/tcp/127.0.0.1/8123) 2>/dev/null && break; sleep 0.5; done
(: < /dev/tcp/127.0.0.1/8123) 2>/dev/null || { journalctl --no-pager -u ntfy | tail; fail "the stand-in for ntfy does not listen"; }
mkdir -p /etc/alpha /var/lib/alpha/notify
echo '{"ntfy_url":"http://127.0.0.1:8123/home"}' > /etc/alpha/notify.json; chmod 600 /etc/alpha/notify.json
systemd-analyze verify /etc/systemd/system/kinolune-notify.{service,path,timer} 2>&1 | grep kinolune-notify && fail "the units"
systemctl start alpha-notify.service kinolune-notify.path
got() { for _ in $(seq 1 40); do [[ "$(cat /tmp/got 2>/dev/null | wc -l)" == "$1" ]] && return; sleep 0.25; done; fail "not $1 notices"; }
/usr/libexec/alpha/alpha-notify mdadm DegradedArray /dev/md/tank
got 1; grep -q '^/home .* urgent$' /tmp/got || fail "the words"
echo "OK a notice goes out by itself"
touch /tmp/down; /usr/libexec/alpha/alpha-notify mdadm DegradedArray /dev/md/attic; sleep 3; got 1
grep -q '"error"' /var/lib/alpha/notify-sent.json || fail "the trouble is not written down"
[[ "$(stat -c %a /var/lib/alpha/notify-sent.json)" == 600 ]] || fail "others can read what was sent"
rm /tmp/down
sed -i 's/"next":"[^"]*"/"next":"2020-01-01T00:00:00Z"/' /var/lib/alpha/notify-sent.json # as if the time had passed
systemctl start kinolune-notify.service
got 2
echo "OK what did not go out goes later, and nothing goes twice"
# The test notice of the page (DIST-081): the helper of the web control asks alpha-notify.
systemctl start alpha-admin-backup.socket
ask() {
    python3 - "$1" <<'EOF'
import json, socket, sys
s = socket.socket(socket.AF_UNIX); s.connect("/run/alpha-admin/backup.sock")
s.sendall(json.dumps({"op": "notify_test", "by": "ntfy", "notify": {"ntfy_url": sys.argv[1]}}).encode() + b"\n")
r = json.loads(s.makefile().readline())
print(r.get("notify", {}).get("error", "") if r.get("ok") else r)
EOF
}
why="$(ask http://127.0.0.1:8123/try)"; [[ -z "${why}" ]] || { journalctl --no-pager | grep alpha-admin | tail; fail "the test: ${why}"; }
got 3; grep -q '^/try .* default$' /tmp/got || fail "the words of the test"
why="$(ask http://127.0.0.1:1/try)"; [[ "${why}" == connect ]] || fail "why the test did not go out: ${why}"
echo "OK the test of the page goes the same way"
EOS
log "ALL CHECKS PASSED"
