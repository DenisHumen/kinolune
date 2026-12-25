#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The real kinolune-console in a pseudo-terminal against the demo alpha-admin
# (the real server on a fake system) over a unix socket, 80x24 and 200x60
# (DIST-039). Needs Go, python3 and dbus-daemon; nothing on this machine is changed.
#
#   distro/console/tests/container-e2e.sh
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
server=""
cleanup() {
    [[ -z "${server}" ]] || kill "${server}" 2>/dev/null || true
    rm -rf "${work}"
}
trap cleanup EXIT

go build -o "${work}/kinolune-console" ./cmd/kinolune-console
(cd ../admin && go test -c -o "${work}/demo" ./internal/server)
# Its fixtures are found from the directory of the package.
cd ../admin/internal/server
ALPHA_ADMIN_DEMO=127.0.0.1:0 ALPHA_ADMIN_DEMO_ADDRESS_TTL=12s ALPHA_ADMIN_DEMO_CONSOLE="${work}/console.sock" \
    "${work}/demo" -test.run '^TestDemoServer$' -test.timeout 0 > "${work}/server.log" 2>&1 &
server=$!
cd - >/dev/null
for _ in $(seq 100); do
    [[ -S "${work}/console.sock" ]] && break
    sleep 0.2
done
[[ -S "${work}/console.sock" ]] || { cat "${work}/server.log"; echo "the demo server did not start" >&2; exit 1; }
python3 -B tests/container_e2e.py "${work}/kinolune-console" "${work}/console.sock" "${work}/server.log"
# The steps of vm-console-e2e.sh that the demo can do, so that they do not rot.
for step in "opening off" "opening on" journal "address keep 192.168.1.30 24 192.168.1.1" \
    "address wait 192.168.1.31 24 192.168.1.1" "update 45.20261218.1"; do
    read -r -a args <<< "${step}"
    E2E_PASSWORD="correct horse" LANG=en_US.UTF-8 USER=anna python3 -B tests/vm_console_e2e.py "${args[@]}" -- \
        "${work}/kinolune-console" --socket "${work}/console.sock"
    echo "OK ${step}"
done
