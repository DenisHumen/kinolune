#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Native LGPL libraries for local and dev builds of the app (LIB-019): our
# libmpv + FFmpeg (tools/mpv) and libsmb2 (tools/libsmb2), the same ones the
# release ships. Without libmpv.so in the APK the app stops at start
# (media_kit loads it in its plugin); without libsmb2 SMB sources fail.
# Android also gets the Media3 FFmpeg audio extension (tools/media3-ffmpeg,
# PLAY-AND-004) built on that FFmpeg: without it the Media3 player (beta)
# plays TrueHD and DTS only by passthrough or a platform decoder.
#
#   native_libs.sh fetch [--any-branch]
#       Download the newest unexpired CI artifacts (libmpv.yml, libsmb2.yml or
#       release-app.yml runs; `main` only unless --any-branch; for Android also
#       media3-ffmpeg-<target> of libmpv.yml) with the gh CLI into the cache,
#       then `install`. Artifacts live 7 days; when none is
#       left, run `gh workflow run libmpv.yml` and `gh workflow run
#       libsmb2.yml` (on main) and fetch again after they finish, or `build`.
#
#   native_libs.sh prebuilt <target>...
#       Download libmpv of this checkout's recipe from the public release
#       `prebuilt` into the cache; needs only curl, no GitHub account, and
#       never expires. Targets of tools/mpv, also those the other commands do
#       not know: macos-arm64, macos-x86_64, ios-arm64, ios-sim-arm64,
#       windows-x86_64 (docs/dev/setup.md). No libsmb2 there.
#
#   native_libs.sh build [<target>...]
#       Build from the recipes: tools/libsmb2 (about a minute per target) and
#       tools/mpv (FFmpeg + mpv, about an hour per target) in Docker, or with
#       a local NDK for android-* when ANDROID_NDK_HOME is set (then also
#       the Media3 FFmpeg extension). Default targets: android-arm64-v8a
#       android-armeabi-v7a android-x86_64 linux-x86_64. Then `install`.
#
#   native_libs.sh install [--linux-bundle <flutter-linux-bundle>]
#       Fill the APK jniLibs (packages/media_kit_libs_android_video) with every
#       Android ABI found in the cache, and the Media3 FFmpeg extension of the
#       ABIs whose FFmpeg matches into packages/pa_player_android/android/
#       ffmpeg-ext (Gradle picks it up there). With --linux-bundle, also put libmpv
#       and libsmb2 into a built Linux bundle (build/linux/x64/<mode>/bundle;
#       needs patchelf), as packaging/app/linux/package.sh does.
#
#   native_libs.sh env
#       Print exports for `flutter run -d linux` against the cache:
#       PKG_CONFIG_PATH (our libmpv instead of libmpv-dev), LIBMPV_LIBRARY_PATH
#       and PA_SMB2_LIB.
#
#   native_libs.sh status
#       What the cache and the jniLibs hold.
#
# The cache is $PA_NATIVE_DIR (default ~/.cache/kinolune-native), one
# directory per artifact, named like the CI artifacts: libmpv-<target>,
# libsmb2-<target>. GH_REPO overrides the repository (default: origin's).
set -euo pipefail

app="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo="$(cd "$app/../../.." && pwd)"
jni="$repo/clients/flutter/packages/media_kit_libs_android_video/android/src/main/jniLibs"
# PLAY-AND-004: the default -PpaFfmpegExtDir of pa_player_android (git-ignored).
ffext="$repo/clients/flutter/packages/pa_player_android/android/ffmpeg-ext"
cache="${PA_NATIVE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/kinolune-native}"
ABIS=(arm64-v8a armeabi-v7a x86_64)
DEFAULT_TARGETS=(android-arm64-v8a android-armeabi-v7a android-x86_64 linux-x86_64)

die() { printf 'native_libs.sh: error: %s\n' "$*" >&2; exit 1; }
log() { printf 'native_libs.sh: %s\n' "$*" >&2; }

usage() { sed -n '4,/^set /{/^set /!p;}' "$0"; exit 2; }

# --- fetch -------------------------------------------------------------------

gh_repo() {
    if [ -n "${GH_REPO:-}" ]; then echo "$GH_REPO"; return; fi
    git -C "$repo" remote get-url origin | sed -E 's#^(git@github.com:|https://github.com/)##; s#\.git$##'
}

# Newest unexpired artifact <name>: prints "<id> <branch> <run id>".
find_artifact() {
    local r="$1" name="$2" any="$3"
    gh api "repos/$r/actions/artifacts?name=$name&per_page=30" \
        --jq '.artifacts[] | select(.expired | not) | "\(.id) \(.workflow_run.head_branch) \(.workflow_run.id)"' \
        | while read -r id branch run; do
            if [ "$any" = 1 ] || [ "$branch" = main ]; then echo "$id $branch $run"; break; fi
        done
}

fetch_one() { # repo name any
    local r="$1" name="$2" any="$3" found id branch run tmp
    found="$(find_artifact "$r" "$name" "$any")"
    if [ -z "$found" ]; then
        log "no unexpired artifact $name$([ "$any" = 1 ] || echo ' on main')"
        return 1
    fi
    read -r id branch run <<<"$found"
    tmp="$(mktemp -d)"
    gh api "repos/$r/actions/artifacts/$id/zip" > "$tmp/a.zip"
    rm -rf "${cache:?}/$name"
    mkdir -p "$cache/$name"
    # Plain extraction into its own directory; nothing in it is executed.
    unzip -q "$tmp/a.zip" -d "$cache/$name"
    rm -rf "$tmp"
    log "$name <- run $run ($branch)"
}

cmd_fetch() {
    local any=0
    [ "${1:-}" = --any-branch ] && any=1
    command -v gh >/dev/null || die "the GitHub CLI (gh) is required: https://cli.github.com"
    command -v unzip >/dev/null || die "unzip is required"
    local r missing=0 t
    r="$(gh_repo)"
    mkdir -p "$cache"
    for t in "${DEFAULT_TARGETS[@]}"; do
        fetch_one "$r" "libmpv-$t" "$any" || missing=1
        fetch_one "$r" "libsmb2-$t" "$any" || missing=1
        # Optional: without it Media3 has no FFmpeg audio decoders.
        if [[ $t == android-* ]]; then fetch_one "$r" "media3-ffmpeg-$t" "$any" || true; fi
    done
    if [ "$missing" = 1 ]; then
        log "some artifacts are missing: start the workflows on main and fetch again when they finish:"
        log "  gh workflow run libmpv.yml --ref main && gh workflow run libsmb2.yml --ref main"
        log "or build them: $0 build"
    fi
    cmd_install
}

# --- prebuilt ----------------------------------------------------------------

cmd_prebuilt() {
    [ $# -gt 0 ] || die "prebuilt needs a target, e.g. macos-arm64"
    local r recipe names t key url
    r="${GH_REPO:-DenisHumen/kinolune}"
    recipe="$("$repo/tools/ci/prebuilt.sh" recipe libmpv)"
    names="$(curl -fsSL "https://api.github.com/repos/$r/releases/tags/prebuilt" \
        | sed -n 's/^ *"name": "\(libmpv-.*\)\.tar\.xz",*$/\1/p')"
    url="https://github.com/$r/releases/download/prebuilt"
    for t in "$@"; do
        # libmpv-<target>-<recipe>[-<toolchain of the runner>]
        key="$(printf '%s\n' "$names" | grep -E "^libmpv-$t-$recipe(-|\$)" | tail -n 1 || true)"
        [ -n "$key" ] || die "no libmpv for $t of recipe $recipe in the release prebuilt: update the checkout to main, or see \`build\` and \`fetch\`"
        rm -rf "${cache:?}/libmpv-$t"
        mkdir -p "$cache/libmpv-$t"
        PA_PREBUILT_URL="$url" "$repo/tools/ci/prebuilt.sh" fetch "$key" "$cache/libmpv-$t"
        log "$cache/libmpv-$t <- $key"
    done
}

# --- build -------------------------------------------------------------------

cmd_build() {
    local targets=("$@") t
    [ "${#targets[@]}" -gt 0 ] || targets=("${DEFAULT_TARGETS[@]}")
    mkdir -p "$cache"
    for t in "${targets[@]}"; do
        case "$t" in
            android-*|linux-x86_64) ;;
            *) die "unsupported target $t (android-<abi> or linux-x86_64)" ;;
        esac
        log "libsmb2 $t"
        if [[ $t == android-* ]] && [ -n "${ANDROID_NDK_HOME:-}" ]; then
            "$repo/tools/libsmb2/build.sh" "$t"
        else
            "$repo/tools/libsmb2/docker-build.sh" "$t"
        fi
        rm -rf "${cache:?}/libsmb2-$t" && cp -a "$repo/tools/libsmb2/out/$t" "$cache/libsmb2-$t"
        log "libmpv $t (FFmpeg + mpv: this takes a while)"
        if [[ $t == android-* ]] && [ -n "${ANDROID_NDK_HOME:-}" ]; then
            "$repo/tools/mpv/build.sh" "$t"
        else
            "$repo/tools/mpv/docker-build.sh" "$t"
        fi
        rm -rf "${cache:?}/libmpv-$t" && cp -a "$repo/tools/mpv/out/$t" "$cache/libmpv-$t"
        if [[ $t == android-* ]] && [ -n "${ANDROID_NDK_HOME:-}" ]; then
            log "Media3 FFmpeg extension $t"
            "$repo/tools/media3-ffmpeg/build.sh" "$t" "$cache/libmpv-$t"
            rm -rf "${cache:?}/media3-ffmpeg-$t" && cp -a "$repo/tools/media3-ffmpeg/out/$t" "$cache/media3-ffmpeg-$t"
        fi
    done
    cmd_install
}

# --- install -----------------------------------------------------------------

cmd_install() {
    local bundle="" abi mpv=() smb=() ext=()
    if [ "${1:-}" = --linux-bundle ]; then
        bundle="${2:?--linux-bundle needs a directory}"
    fi
    for abi in "${ABIS[@]}"; do
        [ -d "$cache/libmpv-android-$abi/lib" ] && mpv+=("$cache/libmpv-android-$abi")
        [ -d "$cache/libsmb2-android-$abi/lib" ] && smb+=("$cache/libsmb2-android-$abi")
        if [ -f "$cache/media3-ffmpeg-android-$abi/BUILDINFO.txt" ] && [ -d "$cache/libmpv-android-$abi/lib" ]; then
            # The extension links the FFmpeg of libmpv by its unversioned SONAMEs: only the same FFmpeg will do.
            if [ "$(ffmpeg_of "$cache/media3-ffmpeg-android-$abi")" = "$(ffmpeg_of "$cache/libmpv-android-$abi")" ]; then
                ext+=("$cache/media3-ffmpeg-android-$abi")
            else
                log "media3-ffmpeg-android-$abi was built on another FFmpeg than libmpv-android-$abi: skipped (fetch or build both again)"
            fi
        fi
    done
    if [ "${#mpv[@]}" -gt 0 ]; then
        "$repo/tools/mpv/bundle.sh" android "$jni" "${mpv[@]}"
    else
        log "no Android libmpv in $cache: APKs built now stop at start"
    fi
    if [ "${#smb[@]}" -gt 0 ]; then
        "$repo/tools/libsmb2/bundle.sh" android "$jni" "${smb[@]}"
    else
        log "no Android libsmb2 in $cache: SMB sources will fail in APKs built now"
    fi
    rm -rf "${ffext:?}"
    if [ "${#ext[@]}" -gt 0 ]; then
        "$repo/tools/media3-ffmpeg/build.sh" merge "$ffext" "${ext[@]}"
    else
        log "no Media3 FFmpeg extension in $cache: Media3 (beta) plays TrueHD and DTS only by passthrough"
    fi
    if [ -n "$bundle" ]; then
        [ -d "$cache/libmpv-linux-x86_64" ] || die "no libmpv-linux-x86_64 in $cache"
        [ -d "$cache/libsmb2-linux-x86_64" ] || die "no libsmb2-linux-x86_64 in $cache"
        "$repo/tools/mpv/bundle.sh" linux "$cache/libmpv-linux-x86_64" "$bundle"
        "$repo/tools/libsmb2/bundle.sh" linux "$cache/libsmb2-linux-x86_64" "$bundle"
    fi
    cmd_status
}

# "ffmpeg <version> (<licence>) sha256=<source tarball>" from a BUILDINFO.txt.
ffmpeg_of() {
    grep -m1 -E '^ *ffmpeg [0-9]' "$1/BUILDINFO.txt" 2>/dev/null | sed 's/^ *//'
}

cmd_env() {
    local mpv="$cache/libmpv-linux-x86_64" smb="$cache/libsmb2-linux-x86_64"
    [ -d "$mpv" ] && printf 'export PKG_CONFIG_PATH=%q\nexport LIBMPV_LIBRARY_PATH=%q\n' \
        "$mpv/lib/pkgconfig" "$mpv/lib/libmpv.so.2"
    local so
    for so in "$smb/lib/libsmb2.so.7" "$smb/lib/libsmb2.so.1"; do
        [ -f "$so" ] && { printf 'export PA_SMB2_LIB=%q\n' "$so"; break; }
    done
    return 0
}

cmd_status() {
    local abi f have
    printf 'cache: %s\n' "$cache"
    for f in "$cache"/lib*-* "$cache"/media3-ffmpeg-*; do [ -d "$f" ] && printf '  %s\n' "$(basename "$f")"; done
    printf 'jniLibs: %s\n' "$jni"
    for abi in "${ABIS[@]}"; do
        have="-"
        [ -d "$jni/$abi" ] && have="$(cd "$jni/$abi" && ls -- *.so 2>/dev/null | tr '\n' ' ')"
        printf '  %s: %s\n' "$abi" "${have:--}"
    done
    printf 'Media3 FFmpeg extension: %s\n' "$ffext"
    for abi in "${ABIS[@]}"; do
        have="-"
        [ -f "$ffext/jniLibs/$abi/libffmpegJNI.so" ] && have=libffmpegJNI.so
        printf '  %s: %s\n' "$abi" "$have"
    done
}

case "${1:-}" in
    fetch) shift; cmd_fetch "$@" ;;
    prebuilt) shift; cmd_prebuilt "$@" ;;
    build) shift; cmd_build "$@" ;;
    install) shift; cmd_install "$@" ;;
    env) cmd_env ;;
    status) cmd_status ;;
    *) usage ;;
esac
