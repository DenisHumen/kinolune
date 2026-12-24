#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# BUG-156: our LGPL-2.1 libsmb2 (tools/libsmb2) as an iOS xcframework for the
# Flutter app. The core opens smb2.framework at run time (ADR-0033); without
# it in the bundle no SMB source opens on an iPhone or iPad. The package
# media_kit_libs_ios_video embeds every xcframework of its Frameworks folder.
#
#   smb-framework.sh <frameworks-dir> <libsmb2-ios-arm64> <libsmb2-ios-sim-arm64>
#
# The inputs are outputs of tools/libsmb2/build.sh (tools/libsmb2/out/<target>).
# Run it after mpv-frameworks.sh, which empties the folder. The app build uses
#   smb-framework.sh clients/flutter/packages/media_kit_libs_ios_video/ios/Frameworks ...
set -euo pipefail

die() { printf 'smb-framework.sh: error: %s\n' "$*" >&2; exit 1; }

[ $# = 3 ] || { sed -n '4,14p' "$0"; exit 2; }
[ "$(uname -s)" = Darwin ] || die "needs macOS with Xcode"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
out="$1" dev="$2" sim="$3"
for pair in "$dev:ios-arm64" "$sim:ios-sim-arm64"; do
    dir="${pair%:*}" target="${pair##*:}"
    [ -f "$dir/smb2.framework/smb2" ] || die "no smb2.framework in $dir (tools/libsmb2/build.sh $target)"
    # Licence and linkage gate: never embed anything but our LGPL build.
    "$ROOT/tools/libsmb2/check-license.sh" --artifact "$dir" >&2 || die "$dir: licence gate"
done

mkdir -p "$out"
rm -rf "$out/smb2.xcframework"
# PKG-013: with our privacy manifest; the outputs of tools/libsmb2 stay as built.
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
for slice in dev sim; do
    mkdir "$stage/$slice"
    cp -R "${!slice}/smb2.framework" "$stage/$slice/"
    cp "$ROOT/packaging/app/apple/smb2.xcprivacy" "$stage/$slice/smb2.framework/PrivacyInfo.xcprivacy"
done
xcodebuild -create-xcframework -framework "$stage/dev/smb2.framework" -framework "$stage/sim/smb2.framework" \
    -output "$out/smb2.xcframework" >&2
echo "smb-framework.sh: wrote $out/smb2.xcframework" >&2
