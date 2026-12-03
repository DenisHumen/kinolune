#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Contract tests of pa-nextcloud (NET-025) against Nextcloud in Docker:
# status.php discovery, Login Flow v2 with the browser step played by
# confirm_login.py, a folder shared by another user, an external storage,
# ETag rescans (PROPFIND counter), previews and a 1 GB chunked upload that
# breaks and resumes. Needs Docker and cargo. Extra arguments go to
# `cargo test` (e.g. `-- login`).
#
#   core/crates/pa-nextcloud/tests/nextcloud/run.sh
#
# PA_NC_IMAGE picks the image (default nextcloud:31-apache), PA_NC_PORT the
# port on 127.0.0.1 (default 18284). The container is pa-test-net025-nc and
# is removed at the end.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
image="${PA_NC_IMAGE:-nextcloud:31-apache}"
port="${PA_NC_PORT:-18284}"
name=pa-test-net025-nc
# Throwaway credentials of the throwaway container.
user=kinolune pass=contract-test
other=bob other_pass=contract-test-bob

cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
docker run -d --name "$name" -p "127.0.0.1:$port:80" \
    -e SQLITE_DATABASE=nextcloud \
    -e NEXTCLOUD_ADMIN_USER="$user" -e NEXTCLOUD_ADMIN_PASSWORD="$pass" \
    -e NEXTCLOUD_TRUSTED_DOMAINS="127.0.0.1 localhost" \
    "$image" >/dev/null

occ() { docker exec -u www-data "$name" php occ "$@"; }
for _ in $(seq 1 180); do
    if occ status 2>/dev/null | grep -q 'installed: true'; then break; fi
    sleep 2
done
for _ in $(seq 1 60); do
    if curl -fs -o /dev/null "http://127.0.0.1:$port/status.php"; then break; fi
    sleep 1
done
# No rate limits on the test's many logins.
occ config:system:set auth.bruteforce.protection.enabled --value=false --type=boolean >/dev/null
occ config:system:set ratelimit.protection.enabled --value=false --type=boolean >/dev/null

# Another user shares a folder with ours.
docker exec -u www-data -e OC_PASS="$other_pass" "$name" php occ user:add --password-from-env "$other" >/dev/null
dav="http://127.0.0.1:$port/remote.php/dav/files"
curl -fs -u "$other:$other_pass" -X MKCOL "$dav/$other/Shared%20Movies" >/dev/null
printf 'shared movie' | curl -fs -u "$other:$other_pass" -T - "$dav/$other/Shared%20Movies/film.mkv" >/dev/null
curl -fs -u "$other:$other_pass" -H 'OCS-APIRequest: true' \
    -d path=/Shared%20Movies -d shareType=0 -d shareWith="$user" \
    "http://127.0.0.1:$port/ocs/v2.php/apps/files_sharing/api/v1/shares" >/dev/null

# An external storage (a local folder inside the container).
occ app:enable files_external >/dev/null
occ config:system:set files_external_allow_create_new_local --value=true --type=boolean >/dev/null
docker exec "$name" sh -c 'mkdir -p /srv/nas && echo nas >/srv/nas/readme.txt && chown -R www-data /srv/nas'
occ files_external:create /NAS local null::null -c datadir=/srv/nas >/dev/null

export PA_NC_URL="http://127.0.0.1:$port"
export PA_NC_USER="$user" PA_NC_PASS="$pass"
export PA_NC_CONFIRM="$here/confirm_login.py"
cd "$here/../../../../.."
cargo test -p pa-nextcloud --features server-tests --test contract_nextcloud -- --test-threads 1 "$@"
