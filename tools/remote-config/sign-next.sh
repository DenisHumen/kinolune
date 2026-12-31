#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The owner's one command for a new remote config:
#   bash tools/remote-config/sign-next.sh <path to kinolune-config.key>
# It takes remote-config.next.json, asks for the password of the key (minisign
# does) and checks the signature with the public key of the app. When anything
# fails, config/ stays as it was. Nothing is committed or sent.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
key=${1:-${KINOLUNE_CONFIG_KEY:-}}
minisign=${MINISIGN:-minisign}
if [ -z "$key" ]; then echo "usage: sign-next.sh <path to kinolune-config.key>" >&2; exit 2; fi
if [ ! -f "$key" ]; then echo "no key at $key" >&2; exit 2; fi
key=$(cd "$(dirname "$key")" && pwd)/$(basename "$key")
if ! command -v "$minisign" >/dev/null; then
  echo "minisign is missing: scoop install minisign (Windows), brew install minisign (Mac)" >&2
  exit 2
fi
serial() { sed -n 's/^ *"serial": *\([0-9]*\).*/\1/p' "$1" | head -1; }
next=$root/tools/remote-config/remote-config.next.json
now=$root/config/remote-config.json
if [ "$(serial "$next")" -le "$(serial "$now")" ]; then
  echo "serial $(serial "$next") is not newer than the published $(serial "$now")" >&2
  exit 1
fi
# The name of the file goes into the signature, and the app checks it.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$next" "$work/remote-config.json"
cp "$root/config/minisign.pub" "$work/minisign.pub"
(cd "$work" && "$minisign" -S -s "$key" -m remote-config.json &&
  "$minisign" -V -p minisign.pub -m remote-config.json)
cp "$work/remote-config.json" "$work/remote-config.json.minisig" "$root/config/"
echo "Signed: serial $(serial "$now"). Now commit config/."
