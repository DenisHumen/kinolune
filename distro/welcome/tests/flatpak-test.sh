#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-061: installs a real (tiny) program and its runtime through libflatpak as an ordinary
# user, from a repository served on this machine. Needs cargo, flatpak, ostree, python3;
# no root, no internet (except for the crates). Seconds after the build.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
server=
trap '[ -z "${server}" ] || kill "${server}"; rm -rf "${work}"' EXIT
export HOME="${work}/home" XDG_DATA_HOME="${work}/home/data" XDG_CACHE_HOME="${work}/home/cache" XDG_RUNTIME_DIR="${work}/run"
mkdir -p "${XDG_DATA_HOME}" "${XDG_CACHE_HOME}" "${XDG_RUNTIME_DIR}" "${work}/remotes.d"
chmod 700 "${XDG_RUNTIME_DIR}"
arch="$(flatpak --default-arch)"

runtime="${work}/runtime" app="${work}/app"
mkdir -p "${runtime}/files/bin" "${runtime}/usr" "${app}/files/bin" "${app}/export"
head -c 3000000 /dev/urandom > "${runtime}/files/data"
cp -r "${runtime}/files/." "${runtime}/usr/"
cat > "${runtime}/metadata" <<META
[Runtime]
name=org.kinolune.Base
runtime=org.kinolune.Base/${arch}/1
sdk=org.kinolune.Base/${arch}/1
META
head -c 2000000 /dev/urandom > "${app}/files/data"
printf '#!/bin/sh\necho hello\n' > "${app}/files/bin/test"
chmod +x "${app}/files/bin/test"
cat > "${app}/metadata" <<META
[Application]
name=org.kinolune.Test
runtime=org.kinolune.Base/${arch}/1
sdk=org.kinolune.Base/${arch}/1
command=test
META
export GNUPGHOME="${work}/gpg"
mkdir -m 700 "${GNUPGHOME}"
gpg --batch --quiet --passphrase '' --quick-generate-key "welcome test" ed25519 sign never 2> /dev/null
sign=(--gpg-sign="$(gpg --list-keys --with-colons | awk -F: '/^fpr/ { print $10; exit }')" --gpg-homedir="${GNUPGHOME}")
flatpak build-export "${sign[@]}" --disable-sandbox --runtime "${work}/repo" "${runtime}" 1 > /dev/null
flatpak build-export "${sign[@]}" --disable-sandbox "${work}/repo" "${app}" stable > /dev/null
flatpak build-update-repo "${sign[@]}" "${work}/repo" > /dev/null

python3 -u - "${work}/repo" > "${work}/port" 2> /dev/null <<'PY' &
import functools, http.server, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
print(server.server_address[1])
server.serve_forever()
PY
server=$!
for _ in $(seq 50); do [ -s "${work}/port" ] && break; sleep 0.1; done
port="$(cat "${work}/port")"
source_file() { # NAME PORT: a source as the owner of the computer would switch it on
    printf '[Flatpak Repo]\nTitle=%s\nUrl=http://127.0.0.1:%s/\n' "$1" "$2" > "${work}/remotes.d/$1.flatpakrepo"
}
source_file testhub "${port}"
echo "GPGKey=$(gpg --export | base64 -w0)" >> "${work}/remotes.d/testhub.flatpakrepo"
source_file nokey "${port}"
source_file gone 1
WELCOME_TEST="${work}" cargo test --locked --package kinolune-welcome --test flatpak -- --ignored --nocapture
