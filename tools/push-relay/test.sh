#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Container test of the push relay prototype with fake APNs/FCM (SRV-023):
# two containers on a private Docker network, the relay and the fake
# gateway; requests come from the host with X-Forwarded-For standing for
# the public address of each home network.
#
#   cargo build --release -p kinolune-push-relay
#   tools/push-relay/test.sh [path/to/kinolune-push-relay]
#
# Names start with pa-test-srv-023- (Docker wants lowercase) and everything is removed at the end
# (shared Docker host: never prune).
set -euo pipefail

bin=${1:-${CARGO_TARGET_DIR:-target}/release/kinolune-push-relay}
here=$(cd "$(dirname "$0")" && pwd)
name=pa-test-srv-023-$$
ctx=$(mktemp -d)

cleanup() {
  docker rm -f "$name-relay" "$name-gw" "$name-get" >/dev/null 2>&1 || true
  docker network rm "$name-net" >/dev/null 2>&1 || true
  docker rmi "$name-img" >/dev/null 2>&1 || true
  rm -rf "$ctx"
}
trap cleanup EXIT

cp "$bin" "$ctx/kinolune-push-relay"
cp "$here/Dockerfile" "$ctx/Dockerfile"
docker build -q -t "$name-img" "$ctx" >/dev/null
docker network create "$name-net" >/dev/null
docker run -d --name "$name-gw" --network "$name-net" "$name-img" \
  --fake-gateway --listen 0.0.0.0:9000 >/dev/null
docker run -d --name "$name-relay" --network "$name-net" -p 127.0.0.1::8080 "$name-img" \
  --listen 0.0.0.0:8080 --apns "http://$name-gw:9000" --fcm "http://$name-gw:9000" \
  --accounts subscriber --trust-forwarded >/dev/null
relay="http://$(docker port "$name-relay" 8080/tcp | head -n1)"

for _ in $(seq 50); do
  curl -fsS "$relay/health" >/dev/null 2>&1 && break
  sleep 0.2
done

home=203.0.113.7
neighbour=198.51.100.9
post() { # path from [account] [body]
  local args=(-s -o /dev/null -w '%{http_code}' -X POST -H "x-forwarded-for: $2")
  [ -n "${3:-}" ] && args+=(-H "authorization: Bearer $3")
  [ -n "${4:-}" ] && args+=(-H 'content-type: application/json' --data "$4")
  curl "${args[@]}" "$relay$1"
}
expect() { # what got want
  if [ "$2" != "$3" ]; then echo "FAIL: $1: got $2, want $3" >&2; exit 1; fi
  echo "ok: $1"
}

expect "no account is refused" "$(post /v1/devices $home '' '{"platform":"fcm","token":"x"}')" 401
expect "home phone registers" "$(post /v1/devices $home subscriber '{"platform":"fcm","token":"home-android"}')" 204
expect "home iPhone registers" "$(post /v1/devices $home subscriber '{"platform":"apns","token":"home-iphone"}')" 204
expect "neighbour registers" "$(post /v1/devices $neighbour subscriber '{"platform":"fcm","token":"elsewhere"}')" 204
expect "new server announces" "$(post /v1/servers/announce $home)" 202
expect "second announce is rate-limited" "$(post /v1/servers/announce $home)" 202
sleep 0.5

deliveries=$(
  docker run --rm --name "$name-get" --network "$name-net" --entrypoint /usr/local/bin/kinolune-push-relay "$name-img" \
  --get "http://$name-gw:9000/deliveries")
echo "deliveries: $deliveries"
count() { grep -o "\"platform\":\"[a-z]*\",\"token\":\"$1\"" <<<"$deliveries" | wc -l | tr -d ' '; }
expect "home Android got one push" "$(count home-android)" 1
expect "home iPhone got one push" "$(count home-iphone)" 1
expect "the neighbour got none" "$(count elsewhere)" 0
for leak in 203.0.113.7 '"name"' '"address"' '"fp"' '"server_id"'; do
  if grep -q -- "$leak" <<<"$deliveries"; then echo "FAIL: $leak in the push" >&2; exit 1; fi
done
echo "ok: no server data in the push"
echo "PASS"
