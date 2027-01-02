#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# PKG-027: what Google Play would refuse, and what a person would miss.
#
#   check-play-bundle.sh <bundle.aab>
#
# Every ABI has the core, the Dart code, libmpv and libsmb2; 64-bit libraries
# are aligned to 16 KB pages; nothing of the full flavor is inside; the store
# billing is; the demo clips are. With BUNDLETOOL also: no device is left out
# for a camera or a microphone it does not have.
set -euo pipefail

aab="${1:?check-play-bundle.sh <bundle.aab>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail=0
bad() { printf 'check-play-bundle.sh: %s\n' "$*" >&2; fail=1; }

unzip -q "$aab" 'base/lib/*' 'base/manifest/*' 'base/dex/*' 'base/assets/flutter_assets/assets/demo-clips/*' -d "$work"
abis=("$work"/base/lib/*/)
for dir in "${abis[@]}"; do
    abi="$(basename "$dir")"
    for lib in libpa_frb.so libapp.so libflutter.so libmpv.so libavcodec.so libsmb2.so; do
        [ -f "$dir/$lib" ] || bad "$abi has no $lib"
    done
    case "$abi" in arm64-v8a | x86_64) ;; *) continue ;; esac
    for so in "$dir"/*.so; do
        while read -r align; do
            (( align >= 0x4000 )) || { bad "$abi/$(basename "$so") is aligned to $align, Google Play asks for 0x4000"; break; }
        done < <(readelf -lW "$so" | awk '$1 == "LOAD" { print $NF }')
    done
done
[ -d "$work/base/lib/arm64-v8a" ] || bad "no arm64-v8a: Google Play asks for 64-bit code"

if grep -a -q -F -e REQUEST_INSTALL_PACKAGES -e InstallResultReceiver -r "$work/base/manifest"; then
    bad "the in-app updater is in the manifest (PKG-018)"
fi
if grep -a -q -F android.permission.RECORD_AUDIO -r "$work/base/manifest"; then
    bad "the app asks for the microphone, which it never uses (BUG-662)"
fi
if [ -n "${BUNDLETOOL:-}" ]; then
    # What is required here hides the app from TV boxes and tablets without it.
    need="$(java -jar "$BUNDLETOOL" dump manifest --bundle "$aab" | tr '\n' ' ' | grep -oE '<uses-feature[^>]*>' | grep -v 'required="false"' || true)"
    [ -z "$need" ] || bad "Google Play hides the app from devices without: $need (BUG-662)"
fi
grep -a -q -F com.android.vending.BILLING -r "$work/base/manifest" || bad "no Play Billing in the manifest: nothing can be bought"
compgen -G "$work/base/assets/flutter_assets/assets/demo-clips/*.mp4" > /dev/null || bad "no demo clips (tools/demo/clips.py)"
"$root/tools/flavor/check-artifacts.sh" store "$aab" || bad "code of the full flavor"

[ "$fail" = 0 ] || exit 1
echo "check-play-bundle.sh: ok, $(( $(stat -c %s "$aab") / 1048576 )) MB, ABIs:$(printf ' %s' "${abis[@]##*/lib/}" | tr -d /)" >&2
