#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# DIST-012: writes the rollout manifest of an OS channel,
# config/os-channels/<channel>.json, and signs it with minisign (the owner's
# key, offline; distro/keys/channels.pub is its public half, carried by the
# OS image). Pages publishes the pair (tools/release/pages_manifests.sh);
# devices install the digest on their own when their cohort is below the
# percent.
#
#   channel-manifest.sh <channel> <digest> <os-version> <percent> [note]
#       start or widen a rollout: 5, 25, 50, 100
#   channel-manifest.sh <channel> --halt [note]
#       stop it: no device installs it, not even by hand
#
# SIGN_KEY: the minisign secret key (default ~/.minisign/minisign.key);
# NO_SIGN=1 writes the manifest only.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
channel=${1:?usage: channel-manifest.sh <channel> <digest> <os-version> <percent> [note] | <channel> --halt [note]}
case "$channel" in stable | beta) ;; *) echo "unknown channel: $channel" >&2; exit 1 ;; esac
out="$root/config/os-channels/$channel.json"
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
mkdir -p "$(dirname "$out")"

if [ "${2:-}" = --halt ]; then
  note=${3:-}
  # Keep what was being rolled out, for people reading the manifest.
  digest=$(jq -r '.digest // ""' "$out" 2>/dev/null || true)
  version=$(jq -r '.os_version // ""' "$out" 2>/dev/null || true)
  jq -n --arg c "$channel" --arg d "$digest" --arg v "$version" --arg t "$now" --arg n "$note" \
    '{version: 1, channel: $c, digest: $d, os_version: $v, percent: 0, halt: true, issued_at: $t, note: $n}' > "$out"
else
  digest=${2:?digest}
  version=${3:?os version}
  percent=${4:?percent}
  note=${5:-}
  case "$digest" in sha256:*) ;; *) echo "digest must be sha256:…" >&2; exit 1 ;; esac
  if ! [[ "$percent" =~ ^[0-9]+$ ]] || [ "$percent" -gt 100 ]; then
    echo "percent must be 0–100" >&2; exit 1
  fi
  jq -n --arg c "$channel" --arg d "$digest" --arg v "$version" --argjson p "$percent" --arg t "$now" --arg n "$note" \
    '{version: 1, channel: $c, digest: $d, os_version: $v, percent: $p, halt: false, issued_at: $t, note: $n}' > "$out"
fi

if [ "${NO_SIGN:-0}" = 1 ]; then
  echo "written, not signed: $out"
  exit 0
fi
rm -f "$out.minisig"
minisign -S -s "${SIGN_KEY:-$HOME/.minisign/minisign.key}" -m "$out"
minisign -V -p "$root/distro/keys/channels.pub" -m "$out"
echo "signed: $out — commit it with its .minisig; Pages publishes the pair"
