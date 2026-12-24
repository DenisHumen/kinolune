#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# PLAY-APL-013: our LGPL-2.1 libmpv and FFmpeg (tools/mpv) as xcframeworks for
# the SwiftPM package MPVLGPL, which AlphaPlayerKit links instead of MPVKit.
# Never rebuilds anything: the inputs are tools/mpv outputs or the CI artifacts
# libmpv-<target> of .github/workflows/libmpv.yml. Lives outside tools/mpv,
# whose files are all part of the libmpv recipe hash (tools/ci/prebuilt.sh).
#
#   make-xcframeworks.sh <out-dir> <libmpv-artifact>...
#
# Artifacts: any of macos-arm64, macos-x86_64 (merged into one universal
# slice), ios-arm64, ios-sim-arm64, tvos-arm64, tvos-sim-arm64 (each from
# its BUILDINFO.txt). Writes <out-dir>/Libmpv.xcframework (module Libmpv:
# mpv/client.h, render.h, render_gl.h, stream_cb.h) and Avcodec, Avfilter,
# Avformat, Avutil, Swresample, Swscale .xcframework (FFmpeg, binaries only;
# its headers go to <out-dir>/ffmpeg-include),
# all dynamic frameworks with install names @rpath/<Name>.framework/<Name>;
# licences and BUILDINFO go into Libmpv.framework. Needs macOS with Xcode.
#
# MPVLGPL_LIBMPV_NAME renames the libmpv framework and its module (default
# Libmpv). BUG-094: media_kit on iOS links and dlopens `Mpv.framework/Mpv`,
# so packaging/app/ios/mpv-frameworks.sh builds the same frameworks as Mpv.
set -euo pipefail

die() { printf 'make-xcframeworks.sh: error: %s\n' "$*" >&2; exit 1; }
log() { printf 'make-xcframeworks.sh: %s\n' "$*" >&2; }

# Same minimums as tools/ffmpeg/lib/targets.sh.
MIN_IOS=15.0
MIN_TVOS=15.0
MIN_MACOS=11.0

LIBMPV_NAME="${MPVLGPL_LIBMPV_NAME:-Libmpv}"
[[ "$LIBMPV_NAME" =~ ^[A-Z][A-Za-z0-9]*$ ]] || die "bad MPVLGPL_LIBMPV_NAME '$LIBMPV_NAME'"

target_of() { sed -n 's/^target: //p' "$1/BUILDINFO.txt" 2>/dev/null; }

# libavcodec.62.dylib -> Avcodec, libmpv.2.dylib -> Libmpv (the Swift module
# name, as in MPVKit). FFmpeg names stay short: FFmpeg is linked without
# -headerpad_max_install_names and has little room for longer install names.
framework_name() {
    local stem="${1#lib}"
    stem="${stem%%.*}"
    [ "$stem" = mpv ] && { echo "$LIBMPV_NAME"; return; }
    printf '%s%s\n' "$(printf '%s' "${stem:0:1}" | tr '[:lower:]' '[:upper:]')" "${stem:1}"
}

# @rpath/<lib>.dylib dependencies of a Mach-O file, one file name per line.
rpath_deps() {
    otool -L "$1" | awk 'NR > 1 && $1 ~ /^@rpath\/lib/ { sub("^@rpath/", "", $1); print $1 }' | sort -u
}

# <platform-key> -> CFBundleSupportedPlatforms value and MinimumOSVersion.
platform_plist() {
    case "$1" in
        ios) echo "iPhoneOS $MIN_IOS" ;;
        ios-sim) echo "iPhoneSimulator $MIN_IOS" ;;
        tvos) echo "AppleTVOS $MIN_TVOS" ;;
        tvos-sim) echo "AppleTVSimulator $MIN_TVOS" ;;
        macos) echo "MacOSX $MIN_MACOS" ;;
    esac
}

info_plist() { # <name> <platform-key>
    local name="$1" id plat min minkey=MinimumOSVersion
    id="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')"
    read -r plat min < <(platform_plist "$2")
    [ "$2" = macos ] && minkey=LSMinimumSystemVersion
    cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleExecutable</key><string>$name</string>
	<key>CFBundleIdentifier</key><string>app.kinolune.lib.$id</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>$name</string>
	<key>CFBundlePackageType</key><string>FMWK</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleSupportedPlatforms</key><array><string>$plat</string></array>
	<key>$minkey</key><string>$min</string>
</dict>
</plist>
PLIST
}

# Fails when a binary has undefined symbols left to dynamic_lookup (they
# would be NULL at run time; iOS refuses them at link time anyway).
check_no_dynamic_lookup() {
    local bin="$1" arch syms
    for arch in $(lipo -archs "$bin"); do
        syms="$(nm -arch "$arch" -m "$bin" | awk '/dynamically looked up/ { print $(NF-3) }')"
        [ -z "$syms" ] || die "$(basename "$bin") ($arch): unresolved dynamic_lookup symbols: $(printf "%s " $syms)"
    done
}

# PKG-013: the privacy manifest of a framework, by the required-reason symbols
# it imports (checked with nm 2026-12-23); avcodec, swresample and swscale
# import none. tools/legal/privacy_manifests.py check-binary looks again.
privacy_manifest() { # <name>
    local dir
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../privacy" && pwd)"
    case "$1" in
        "$LIBMPV_NAME") echo "$dir/Libmpv.xcprivacy" ;;
        Avformat|Avutil|Avfilter) echo "$dir/FFmpeg.xcprivacy" ;;
    esac
}

# make_slice <stage-dir> <platform-key> <artifact>...   (several = lipo)
make_slice() {
    local stage="$1" key="$2"; shift 2
    local first="$1" queue="libmpv.2.dylib" seen=" " lib name fw bin dep depname src res privacy
    [ -f "$first/lib/libmpv.2.dylib" ] || die "no lib/libmpv.2.dylib in $first"
    mkdir -p "$stage"
    while [ -n "$queue" ]; do
        lib="${queue%% *}"
        queue="${queue#"$lib"}"; queue="${queue# }"
        case "$seen" in *" $lib "*) continue ;; esac
        seen="$seen$lib "
        name="$(framework_name "$lib")"
        fw="$stage/$name.framework"
        rm -rf "$fw"
        if [ "$key" = macos ]; then
            # macOS frameworks are versioned bundles.
            mkdir -p "$fw/Versions/A/Resources"
            bin="$fw/Versions/A/$name"
            res="$fw/Versions/A/Resources"
        else
            mkdir -p "$fw"
            bin="$fw/$name"
            res="$fw"
        fi
        local slices=()
        for src in "$@"; do
            [ -f "$src/lib/$lib" ] || die "no lib/$lib in $src"
            slices+=("$src/lib/$lib")
        done
        if [ "${#slices[@]}" -gt 1 ]; then lipo -create "${slices[@]}" -output "$bin"
        else cp "${slices[0]}" "$bin"; fi
        chmod 0755 "$bin"
        local args=(-id "@rpath/$name.framework/$name")
        while IFS= read -r dep; do
            [ "$dep" = "$lib" ] && continue
            depname="$(framework_name "$dep")"
            args+=(-change "@rpath/$dep" "@rpath/$depname.framework/$depname")
            queue="$queue $dep"; queue="${queue# }"
        done < <(rpath_deps "$bin")
        local msg
        msg="$(install_name_tool "${args[@]}" "$bin" 2>&1)" || die "install_name_tool failed for $name: $msg"
        otool -L "$bin" | grep -q '@rpath/lib' && die "$name still links a bare @rpath dylib"
        check_no_dynamic_lookup "$bin"
        info_plist "$name" "$key" > "$res/Info.plist"
        privacy="$(privacy_manifest "$name")"
        [ -z "$privacy" ] || cp "$privacy" "$res/PrivacyInfo.xcprivacy"
        if [ "$name" = "$LIBMPV_NAME" ]; then
            local hdr="$fw/Headers" mod="$fw/Modules"
            if [ "$key" = macos ]; then
                hdr="$fw/Versions/A/Headers"; mod="$fw/Versions/A/Modules"
            fi
            mkdir -p "$hdr" "$mod" "$res/licenses"
            cp "$first"/include/mpv/*.h "$hdr/"
            {
                echo "// Umbrella header of the $LIBMPV_NAME module (PLAY-APL-013)."
                for h in "$hdr"/*.h; do
                    [ "$(basename "$h")" = "$LIBMPV_NAME.h" ] || echo "#include \"$(basename "$h")\""
                done
            } > "$hdr/$LIBMPV_NAME.h"
            printf 'framework module %s {\n    umbrella header "%s.h"\n    export *\n    module * { export * }\n}\n' \
                "$LIBMPV_NAME" "$LIBMPV_NAME" > "$mod/module.modulemap"
            cp "$first"/share/licenses/* "$res/licenses/"
            for src in "$@"; do
                cp "$src/BUILDINFO.txt" "$res/licenses/BUILDINFO-$(target_of "$src").txt"
            done
        fi
        if [ "$key" = macos ]; then
            ln -sfn A "$fw/Versions/Current"
            ln -sfn "Versions/Current/$name" "$fw/$name"
            ln -sfn Versions/Current/Resources "$fw/Resources"
            [ -d "$fw/Versions/A/Headers" ] && ln -sfn Versions/Current/Headers "$fw/Headers"
            [ -d "$fw/Versions/A/Modules" ] && ln -sfn Versions/Current/Modules "$fw/Modules"
        fi
        # install_name_tool voids signatures; Xcode re-signs on embedding.
        codesign --force --sign - --timestamp=none "$fw" >/dev/null 2>&1 || die "codesign failed for $fw"
        log "$key: $name.framework <- $lib ($(lipo -archs "$bin"))"
    done
}

main() {
    [ $# -ge 2 ] || { sed -n '4,18p' "$0"; exit 2; }
    [ "$(uname -s)" = Darwin ] || die "needs macOS with Xcode"
    local out="$1"; shift
    local tool
    for tool in lipo install_name_tool otool codesign nm xcodebuild; do
        command -v "$tool" >/dev/null || die "$tool is required (Xcode)"
    done
    local a t mac=() ios="" iossim="" tvos="" tvossim=""
    for a in "$@"; do
        t="$(target_of "$a")"
        case "$t" in
            macos-arm64|macos-x86_64) mac+=("$a") ;;
            ios-arm64) ios="$a" ;;
            ios-sim-arm64) iossim="$a" ;;
            tvos-arm64) tvos="$a" ;;
            tvos-sim-arm64) tvossim="$a" ;;
            *) die "$a is not an Apple libmpv artifact (target: ${t:-none})" ;;
        esac
    done
    local stage
    stage="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '$stage'" EXIT
    local keys=()
    [ "${#mac[@]}" -gt 0 ] && { make_slice "$stage/macos" macos "${mac[@]}"; keys+=(macos); }
    [ -n "$ios" ] && { make_slice "$stage/ios" ios "$ios"; keys+=(ios); }
    [ -n "$iossim" ] && { make_slice "$stage/ios-sim" ios-sim "$iossim"; keys+=(ios-sim); }
    [ -n "$tvos" ] && { make_slice "$stage/tvos" tvos "$tvos"; keys+=(tvos); }
    [ -n "$tvossim" ] && { make_slice "$stage/tvos-sim" tvos-sim "$tvossim"; keys+=(tvos-sim); }

    mkdir -p "$out"
    local fw name k args
    for fw in "$stage/${keys[0]}"/*.framework; do
        name="$(basename "$fw" .framework)"
        args=()
        for k in "${keys[@]}"; do
            [ -d "$stage/$k/$name.framework" ] || die "$name.framework missing for $k"
            args+=(-framework "$stage/$k/$name.framework")
        done
        rm -rf "$out/$name.xcframework"
        xcodebuild -create-xcframework "${args[@]}" -output "$out/$name.xcframework" >/dev/null \
            || die "xcodebuild -create-xcframework failed for $name"
        log "$out/$name.xcframework (${keys[*]})"
    done

    # PLAY-APL-005: the FFmpeg headers of this very build, for the C target
    # PAFFmpeg (the frameworks themselves stay binaries only). They are the
    # same for every Apple target.
    rm -rf "$out/ffmpeg-include"
    mkdir -p "$out/ffmpeg-include"
    for k in libavcodec libavformat libavutil libswresample libswscale; do
        [ -d "$1/include/$k" ] || die "no include/$k in $1"
        cp -R "$1/include/$k" "$out/ffmpeg-include/"
    done
    log "$out/ffmpeg-include"
}

main "$@"
