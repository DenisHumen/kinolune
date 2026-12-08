#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# BUG-094: our LGPL-2.1 libmpv and FFmpeg (tools/mpv) as iOS xcframeworks for
# media_kit in the Flutter app (package media_kit_libs_ios_video). Never
# rebuilds anything; the inputs are tools/mpv outputs or the CI artifacts
# libmpv-ios-arm64 and libmpv-ios-sim-arm64 (libmpv.yml, or the release
# `prebuilt`, tools/ci/prebuilt.sh). Same frameworks as clients/apple/MPVLGPL
# (PLAY-APL-013, ADR-0183), only libmpv is called Mpv: media_kit_video links
# `-framework Mpv` and media_kit opens `Mpv.framework/Mpv`.
#
#   mpv-frameworks.sh <frameworks-dir> <libmpv-ios-arm64> <libmpv-ios-sim-arm64>
#
# Writes <frameworks-dir>/Mpv.xcframework and Avcodec, Avfilter, Avformat,
# Avutil, Swresample, Swscale .xcframework (dynamic, iOS 15+, simulator arm64
# only), and <frameworks-dir>/.symlinks/mpv/ios and .../ios-simulator with a
# link to each framework of that slice: media_kit_video's podspec searches
# frameworks there. The app build uses
#   mpv-frameworks.sh clients/flutter/packages/media_kit_libs_ios_video/ios/Frameworks ...
set -euo pipefail

die() { printf 'mpv-frameworks.sh: error: %s\n' "$*" >&2; exit 1; }
log() { printf 'mpv-frameworks.sh: %s\n' "$*" >&2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
target_of() { sed -n 's/^target: //p' "$1/BUILDINFO.txt" 2>/dev/null; }

[ $# = 3 ] || { sed -n '4,20p' "$0"; exit 2; }
[ "$(uname -s)" = Darwin ] || die "needs macOS with Xcode"
out="$1" dev="$2" sim="$3"
[ "$(target_of "$dev")" = ios-arm64 ] || die "$dev is not a libmpv-ios-arm64 artifact"
[ "$(target_of "$sim")" = ios-sim-arm64 ] || die "$sim is not a libmpv-ios-sim-arm64 artifact"

# Licence gate first: never wrap a GPL or nonfree build.
for a in "$dev" "$sim"; do
    grep -q '^mpv licence: LGPL' "$a/BUILDINFO.txt" || die "$a: mpv is not LGPL (BUILDINFO.txt)"
    grep -q '^ffmpeg licence: LGPL version 2.1' "$a/BUILDINFO.txt" || die "$a: FFmpeg is not LGPL-2.1 (BUILDINFO.txt)"
done

mkdir -p "$out"
out="$(cd "$out" && pwd)"
rm -rf "$out"/*.xcframework "$out/.symlinks"
MPVLGPL_LIBMPV_NAME=Mpv "$ROOT/clients/apple/MPVLGPL/scripts/make-xcframeworks.sh" "$out" "$dev" "$sim"

# <xcframework>/<slice>/<Name>.framework for the slice with this platform
# variant ("" = device, "simulator").
slice_of() { # <xcframework> <variant>
    local plist="$1/Info.plist" i=0 id variant
    while id="$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:LibraryIdentifier" "$plist" 2>/dev/null)"; do
        variant="$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:SupportedPlatformVariant" "$plist" 2>/dev/null || true)"
        [ "$variant" = "$2" ] && { echo "$id"; return; }
        i=$((i + 1))
    done
    die "no ${2:-device} slice in $1"
}

for dir in ios:"" ios-simulator:simulator; do
    link="$out/.symlinks/mpv/${dir%%:*}"
    mkdir -p "$link"
    for xc in "$out"/*.xcframework; do
        name="$(basename "$xc" .xcframework)"
        id="$(slice_of "$xc" "${dir#*:}")"
        ln -sfn "../../../$name.xcframework/$id/$name.framework" "$link/$name.framework"
    done
    [ -f "$link/Mpv.framework/Mpv" ] || die "no Mpv.framework in $link"
    log "$link -> $(readlink "$link/Mpv.framework")"
done
