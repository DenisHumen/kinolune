#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The owner deletes a film right after `docker run`, with nothing to set up
# (SRV-030), though it belongs to somebody else on the computer; the server
# itself still cannot change a file.
#
#   packaging/server/test/delete-smoke.sh <image>
set -euo pipefail

image=${1:?usage: delete-smoke.sh <image>}
name=kinolune-delete-$$
films=$(mktemp -d "${TMPDIR:-/var/tmp}/kinolune-films.XXXXXX")
cleanup() {
    docker rm -fv "$name" >/dev/null 2>&1 || true
    in_films rm -rf "/f/Dune (2021)" "/f/Heat (1995)" /f/Papers /f/.kinolune-trash >/dev/null 2>&1 || true
    rm -rf "$films" 2>/dev/null || true
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; docker logs "$name" 2>&1 | tail -20 >&2; exit 1; }
in_films() { docker run --rm --network none --user 0:0 -v "$films:/f" --entrypoint "$1" "$image" "${@:2}"; }

# Films of the user 1000, whom nobody else may write for.
in_films sh -c 'cd /f && for d in "Dune (2021)" "Heat (1995)"; do mkdir "$d"; head -c 5000 /dev/urandom > "$d/film.mkv"; echo 1 > "$d/film.ru.srt"; done
    mv "Dune (2021)/film.mkv" "Dune (2021)/Dune.2021.mkv"; mv "Heat (1995)/film.mkv" "Heat (1995)/Heat.1995.mkv"
    mv "Dune (2021)/film.ru.srt" "Dune (2021)/Dune.2021.ru.srt"; mv "Heat (1995)/film.ru.srt" "Heat (1995)/Heat.1995.ru.srt"
    mkdir Papers; echo money > Papers/tax.txt; chown -R 1000:1000 /f; chmod -R go-w /f; chmod 755 /f'
docker run -d --name "$name" --read-only --tmpfs /tmp --security-opt no-new-privileges \
    --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add DAC_OVERRIDE --cap-add CHOWN \
    -v "$films:/films" -e ALPHA_MEDIA_MDNS=off -e ALPHA_MEDIA_METADATA=off -e ALPHA_MEDIA_READ_ONLY=on "$image" >/dev/null
api() { # <path> [json]
    docker exec "$name" wget -q -O - --no-check-certificate --header 'Content-Type: application/json' \
        ${token:+--header "Authorization: Bearer $token"} ${2:+--post-data "$2"} "https://127.0.0.1:8487$1"
}
token=
for _ in $(seq 30); do
    answer=$(api /api/v1/auth/setup '{"name":"Admin","password":"correct horse battery"}' 2>/dev/null) && break
    sleep 1
done
token=$(sed 's/.*"access_token":"\([^"]*\)".*/\1/' <<<"$answer")
api /api/v1/libraries '{"name":"Films","path":"/films"}' >/dev/null || fail "no library"
id_of() { api '/api/v1/items?kind=movie' | tr '{' '\n' | sed -n "s/.*\"id\":\"\(m[0-9]*\)\".*\"title\":\"$1\".*/\1/p"; }
for _ in $(seq 30); do
    dune=$(id_of Dune) heat=$(id_of Heat)
    [[ -n $dune && -n $heat ]] && break
    sleep 1
done
[[ -n $dune && -n $heat ]] || fail "the films were not found"

api /api/v1/deletions "{\"items\":[\"$dune\"],\"permanent\":true}" >/dev/null || fail "a film was not deleted for good"
api /api/v1/deletions "{\"items\":[\"$heat\"]}" >/dev/null || fail "a film did not go to the trash"
left=$(in_films find /f -type f)
grep -q 'Dune' <<<"$left" && fail "Dune is still there: $left"
grep -q 'kinolune-trash/.*Heat.1995.mkv' <<<"$left" || fail "Heat is not in the trash: $left"
grep -q 'Papers/tax.txt' <<<"$left" || fail "more than films is gone: $left"
echo "OK: one film is gone for good, one is in the trash, the papers are there"

for try in 'echo x > /films/hack' 'rm /films/Papers/tax.txt' 'rm -r /films/.kinolune-trash'; do
    docker exec -u 10001 "$name" sh -c "$try" 2>/dev/null && fail "the server itself did: $try"
done
[[ $(docker exec "$name" sed -n 's/^CapEff:\t*//p' /proc/1/status) == 0000000000000000 ]] || fail "the server kept a right"
# And holds back where everybody may write (whole-computer-smoke.sh tries it).
said=$(docker logs "$name" 2>&1 | grep -E 'changes files only in its own folders|give up the right') || true
[[ $said == *'changes files only in its own folders'* ]] || fail "the server holds nothing back: ${said:-not a word}"
echo "OK: the server itself changes nothing"
