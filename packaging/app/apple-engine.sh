#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# PLAY-APL-014 (ADR-NNNN): puts our own Apple engine (pa_player_apple,
# AlphaPlayerKit) into the next build of the Flutter app. Without it the app
# builds as before and does not offer the engine.
#
#   apple-engine.sh on <macos|ios>    (flutter pub get and build come after)
#   apple-engine.sh off               (then mpv-frameworks.sh of the platform)
#
# Needs both, for the platform (macos; ios and ios-sim):
#   clients/apple/MPVLGPL/Frameworks             scripts/make-xcframeworks.sh
#   tools/bindings/PACore/PACoreFFI.xcframework  tools/bindings/build-xcframework.sh
# and, for iOS, smb2.xcframework stays where smb-framework.sh put it.
#
# AlphaPlayerKit brings libmpv and FFmpeg with it (Libmpv.framework,
# Avcodec.framework, ... through SwiftPM), and media_kit wants the same ones
# as pods. Two copies cannot be in one app, so the pods get only a tiny
# Mpv.framework that re-exports Libmpv.framework: one libmpv, one FFmpeg.
#
# Writes clients/flutter/app/pubspec_overrides.yaml (not in git): pub then
# ignores `dependency_overrides` of pubspec.yaml, so they are copied into it.
# Do not commit what `flutter pub get` changes in the runner after `on`.
set -euo pipefail

die() { printf 'apple-engine.sh: error: %s\n' "$*" >&2; exit 1; }
log() { printf 'apple-engine.sh: %s\n' "$*" >&2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/clients/flutter/app"
PACKAGES="$ROOT/clients/flutter/packages"
MPVLGPL="$ROOT/clients/apple/MPVLGPL/Frameworks"
CORE="$ROOT/tools/bindings/PACore/PACoreFFI.xcframework"
OVERRIDES="$APP/pubspec_overrides.yaml"
MARK='# Written by packaging/app/apple-engine.sh'

# slice_of <xcframework> <platform> <variant>: the folder of the slice.
slice_of() {
    local plist="$1/Info.plist" i=0 id platform variant
    [ -f "$plist" ] || die "no $1 (see the head of this script)"
    while id="$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:LibraryIdentifier" "$plist" 2>/dev/null)"; do
        platform="$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:SupportedPlatform" "$plist")"
        variant="$(/usr/libexec/PlistBuddy -c "Print :AvailableLibraries:$i:SupportedPlatformVariant" "$plist" 2>/dev/null || true)"
        [ "$platform" = "$2" ] && [ "$variant" = "$3" ] && { echo "$id"; return; }
        i=$((i + 1))
    done
    die "no $2 ${3:-device} slice in $1"
}

info_plist() { # <CFBundleSupportedPlatforms value> <minimum key> <minimum>
    cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleExecutable</key><string>Mpv</string>
	<key>CFBundleIdentifier</key><string>app.kinolune.lib.mpv</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>Mpv</string>
	<key>CFBundlePackageType</key><string>FMWK</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleSupportedPlatforms</key><array><string>$1</string></array>
	<key>$2</key><string>$3</string>
</dict>
</plist>
PLIST
}

# shim <out-binary> <folder with Libmpv.framework> <sdk> <target suffix>
# Every architecture Libmpv has.
shim() {
    local out="$1" from="$2" sdk="$3" os="$4" arch flags=()
    for arch in $(lipo -archs "$from/Libmpv.framework/Libmpv"); do
        xcrun --sdk "$sdk" clang -target "$arch-apple-$os" -dynamiclib -x c /dev/null \
            -install_name @rpath/Mpv.framework/Mpv -F "$from" -Wl,-reexport_framework,Libmpv \
            -Wl,-headerpad_max_install_names -o "$work/Mpv-$arch"
        flags+=("$work/Mpv-$arch")
    done
    lipo -create "${flags[@]}" -output "$out"
    rm -f "${flags[@]}"
    xcrun dyld_info -exports "$out" 2>/dev/null | grep -q Libmpv \
        || otool -l "$out" | grep -q LC_REEXPORT_DYLIB || die "$out does not re-export Libmpv"
}

# links <dir> <Mpv.framework> <Libmpv.framework>: where media_kit_video looks
# for `-framework Mpv` (and the linker for what it re-exports).
links() {
    mkdir -p "$1"
    ln -sfn "$2" "$1/Mpv.framework"
    ln -sfn "$3" "$1/Libmpv.framework"
}

on_macos() {
    local dir="$PACKAGES/media_kit_libs_macos_video/macos/Frameworks" slice fw
    slice="$MPVLGPL/Libmpv.xcframework/$(slice_of "$MPVLGPL/Libmpv.xcframework" macos "")"
    slice_of "$CORE" macos "" >/dev/null
    mkdir -p "$dir"
    rm -rf "$dir"/*.framework "$dir/.symlinks"
    fw="$dir/Mpv.framework"
    mkdir -p "$fw/Versions/A/Resources"
    shim "$fw/Versions/A/Mpv" "$slice" macosx macos12.0
    info_plist MacOSX LSMinimumSystemVersion 12.0 > "$fw/Versions/A/Resources/Info.plist"
    ln -sfn A "$fw/Versions/Current"
    ln -sfn Versions/Current/Mpv "$fw/Mpv"
    ln -sfn Versions/Current/Resources "$fw/Resources"
    codesign --force --sign - --timestamp=none "$fw" 2>/dev/null || die "codesign failed for $fw"
    links "$dir/.symlinks/mpv/macos" "$fw" "$slice/Libmpv.framework"
}

on_ios() {
    local dir="$PACKAGES/media_kit_libs_ios_video/ios/Frameworks" key variant sdk plat os slice fw name args=()
    # The device alone, or the simulator alone, is enough for a build of it.
    # A subshell each: `die` leaves the one it is in.
    (slice_of "$CORE" ios "") >/dev/null 2>&1 || (slice_of "$CORE" ios simulator) >/dev/null 2>&1 \
        || die "no iOS slice in $CORE"
    mkdir -p "$dir"
    for name in Mpv Avcodec Avfilter Avformat Avutil Swresample Swscale; do rm -rf "$dir/$name.xcframework"; done
    rm -rf "$dir/.symlinks"
    for key in ios ios-simulator; do
        case "$key" in
            ios) variant="" sdk=iphoneos plat=iPhoneOS os=ios15.0 ;;
            *) variant=simulator sdk=iphonesimulator plat=iPhoneSimulator os=ios15.0-simulator ;;
        esac
        slice="$MPVLGPL/Libmpv.xcframework/$(slice_of "$MPVLGPL/Libmpv.xcframework" ios "$variant")"
        fw="$work/$key/Mpv.framework"
        mkdir -p "$fw"
        shim "$fw/Mpv" "$slice" "$sdk" "$os"
        info_plist "$plat" MinimumOSVersion 15.0 > "$fw/Info.plist"
        codesign --force --sign - --timestamp=none "$fw" 2>/dev/null || die "codesign failed for $fw"
        args+=(-framework "$fw")
    done
    xcodebuild -create-xcframework "${args[@]}" -output "$dir/Mpv.xcframework" >/dev/null
    for key in ios ios-simulator; do
        [ "$key" = ios ] && variant="" || variant=simulator
        links "$dir/.symlinks/mpv/$key" \
            "$dir/Mpv.xcframework/$(slice_of "$dir/Mpv.xcframework" ios "$variant")/Mpv.framework" \
            "$MPVLGPL/Libmpv.xcframework/$(slice_of "$MPVLGPL/Libmpv.xcframework" ios "$variant")/Libmpv.framework"
    done
}

ours() { [ -f "$OVERRIDES" ] && [ "$(head -n1 "$OVERRIDES")" = "$MARK" ]; }

write_overrides() {
    [ ! -f "$OVERRIDES" ] || ours || die "$OVERRIDES is not from this script: add pa_player_apple there by hand"
    {
        echo "$MARK"
        # The section as it is, up to the next key.
        awk '/^dependency_overrides:/ { on = 1; print; next } on && /^[^ #]/ { on = 0 } on && NF' "$APP/pubspec.yaml"
        printf '  pa_player_apple:\n    path: ../packages/pa_player_apple\n'
    } > "$OVERRIDES"
    grep -q '^dependency_overrides:' "$OVERRIDES" || die "no dependency_overrides in pubspec.yaml"
}

case "${1:-} ${2:-}" in
    "on macos" | "on ios")
        [ "$(uname -s)" = Darwin ] || die "needs macOS with Xcode"
        work="$(mktemp -d)"
        trap 'rm -rf "$work"' EXIT
        "on_$2"
        write_overrides
        log "the next build of the app for $2 has our engine"
        ;;
    "off ")
        if ours; then rm -f "$OVERRIDES"; fi
        log "off: run packaging/app/<platform>/mpv-frameworks.sh and flutter pub get again"
        ;;
    *) sed -n '4,25p' "$0"; exit 2 ;;
esac
