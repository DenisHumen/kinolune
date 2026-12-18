#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# SITE-004: puts the signed manifests into the GitHub Pages tree <site>:
#   /config/remote-config.json(.minisig), /config/minisign.pub
#       the remote config (Twitch values, flags), signed offline by the owner;
#       the second mirror of pa-remote-config after raw.githubusercontent.com;
#   /updates/app/{stable,beta}/releases.json(.minisig)
#       the release manifest of the newest app release of each channel,
#       signed in release-app.yml with the release key;
#   /updates/os/<channel>.json(.minisig)
#       the staged rollout of the OS image (DIST-012), signed offline.
# Nothing is signed here: files are copied byte for byte, and each is checked
# first with the public key the clients use, so Pages never serves a pair that
# clients would refuse. Needs gh (GH_TOKEN), jq and minisign.
#
#   tools/release/pages_manifests.sh <site-dir>
set -euo pipefail

site=${1:?usage: pages_manifests.sh <site-dir>}
repo=${GITHUB_REPOSITORY:-DenisHumen/kinolune}
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
summary=${GITHUB_STEP_SUMMARY:-/dev/null}

# verify <public key line> <file> <signature> <file name in the trusted comment>
verify() {
  minisign -V -q -P "$1" -m "$2" -x "$3" >/dev/null 2>&1 &&
    sed -n 3p "$3" | tr '\t' '\n' | grep -qx "file:$4"
}

echo "### Signed manifests (SITE-004)" >> "$summary"

# 1. Remote config, verified with the key compiled into the apps.
cfg="$root/config"
config_key=$(sed -n 2p "$cfg/minisign.pub")
if verify "$config_key" "$cfg/remote-config.json" "$cfg/remote-config.json.minisig" remote-config.json; then
  mkdir -p "$site/config"
  cp "$cfg/remote-config.json" "$cfg/remote-config.json.minisig" "$cfg/minisign.pub" "$site/config/"
  serial=$(jq -r .serial "$cfg/remote-config.json")
  echo "config/remote-config.json: serial $serial"
  echo "- \`config/remote-config.json\`: serial $serial" >> "$summary"
else
  echo "::warning::config/remote-config.json does not verify with config/minisign.pub (not re-signed yet?): not published on Pages"
  echo "- \`config/remote-config.json\`: **not published** (bad signature)" >> "$summary"
fi

# 2. OS channel manifests (DIST-012): config/os-channels/<channel>.json,
# written by distro/scripts/channel-manifest.sh and signed offline by the
# owner, verified with the key the OS image carries.
os_key_file="$root/distro/keys/channels.pub"
for f in "$cfg"/os-channels/*.json; do
  [ -e "$f" ] || break
  name=$(basename "$f")
  if [ ! -s "$os_key_file" ]; then
    echo "::warning::$name: no distro/keys/channels.pub, OS channel manifests are not published"
    break
  fi
  if verify "$(grep -v '^untrusted comment:' "$os_key_file" | sed -n 1p)" "$f" "$f.minisig" "$name"; then
    mkdir -p "$site/updates/os"
    cp "$f" "$f.minisig" "$site/updates/os/"
    echo "updates/os/$name: $(jq -r '"\(.digest) \(.percent)% halt=\(.halt)"' "$f")"
    echo "- \`updates/os/$name\`: $(jq -r '"\(.percent)%, halt \(.halt)"' "$f")" >> "$summary"
  else
    echo "::error::$name does not verify with distro/keys/channels.pub"
    exit 1
  fi
done

# 3. Release manifests, verified with the release key from the remote config.
release_key=$(jq -r '.updates.release_public_key // empty' "$cfg/remote-config.json")
if [ -z "$release_key" ]; then
  echo "::warning::No updates.release_public_key in config/remote-config.json: release manifests are not published"
  exit 0
fi
gh release list --repo "$repo" --exclude-drafts --limit 60 \
    --json tagName,isPrerelease,publishedAt \
    -q 'sort_by(.publishedAt) | reverse | .[] | "\(.tagName) \(.isPrerelease)"' > "$tmp/releases.txt"
for channel in beta stable; do
  found=
  while read -r tag pre; do
    case "$tag" in app-v*) ;; *) continue ;; esac
    [ "$channel" = stable ] && [ "$pre" = true ] && continue
    d="$tmp/$tag"; mkdir -p "$d"
    if [ ! -f "$d/releases.json" ]; then
      gh release download "$tag" --repo "$repo" -D "$d" \
        -p releases.json -p releases.json.minisig 2>/dev/null || true
    fi
    # Only the newest release of the channel counts: an older manifest
    # would advertise an older version. Releases before SITE-004 have none.
    if [ ! -s "$d/releases.json" ] || [ ! -s "$d/releases.json.minisig" ]; then
      echo "$channel: $tag has no releases.json yet"
      break
    fi
    if ! verify "$release_key" "$d/releases.json" "$d/releases.json.minisig" releases.json; then
      echo "::error::$tag: releases.json does not verify with updates.release_public_key"
      exit 1
    fi
    if [ "$(jq -r .tag "$d/releases.json")" != "$tag" ]; then
      echo "::error::$tag: releases.json describes $(jq -r .tag "$d/releases.json")"
      exit 1
    fi
    mkdir -p "$site/updates/app/$channel"
    cp "$d/releases.json" "$d/releases.json.minisig" "$site/updates/app/$channel/"
    found=$tag
    break
  done < "$tmp/releases.txt"
  if [ -n "$found" ]; then
    echo "updates/app/$channel: $found"
    echo "- \`updates/app/$channel/releases.json\`: $found" >> "$summary"
  else
    echo "- \`updates/app/$channel/releases.json\`: none yet" >> "$summary"
  fi
done
