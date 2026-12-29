#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# shellcheck disable=SC2034 # pinned checksums are read by name (${!var}) per architecture
#
# Package a Flutter Linux release bundle (R01-REL).
#
#   package.sh <bundle-dir> <version> <out-dir>
#
# Writes to <out-dir>:
#   kinolune-<version>-linux-<arch>.tar.gz   the bundle plus licences
#   kinolune-<version>-<arch>.AppImage       the same bundle as an AppImage
#
# <arch> is x86_64 or aarch64 (PKG-026), read from the bundle's executable;
# the matching appimagetool must run on this host (build arm64 on arm64).
#
# libmpv is NOT bundled by default: media_kit on Linux links the system libmpv
# (see packaging/app/README.md). With PA_LIBMPV_DIR=<libmpv-linux-x86_64 (or -arm64)
# artifact> (tools/mpv, PLAY-002) our LGPL libmpv + FFmpeg go into lib/ via
# tools/mpv/bundle.sh (needs patchelf), with their licences.
# With PA_LIBSMB2_DIR=<libsmb2-linux-x86_64 (-arm64) artifact> (tools/libsmb2, LIB-019)
# our LGPL libsmb2 goes into lib/libsmb2.so.7 the same way
# (tools/libsmb2/bundle.sh), with its licences.
#
# Needs: tar, gzip, curl, sha256sum, patchelf. appimagetool and the AppImage runtime are
# downloaded at pinned versions and verified by SHA-256 (override the cache
# directory with PA_APPIMAGE_TOOLS).
set -euo pipefail

APPIMAGETOOL_BASE="https://github.com/AppImage/appimagetool/releases/download/1.9.1"
APPIMAGETOOL_SHA256_x86_64="ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0"
APPIMAGETOOL_SHA256_aarch64="f0837e7448a0c1e4e650a93bb3e85802546e60654ef287576f46c71c126a9158"
RUNTIME_BASE="https://github.com/AppImage/type2-runtime/releases/download/20251108"
RUNTIME_SHA256_x86_64="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d"
RUNTIME_SHA256_aarch64="00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444"

APP_ID="app.kinolune"
APP_NAME="Kinolune"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app_pkg="$(cd "$here/.." && pwd)"
repo_root="$(cd "$app_pkg/../.." && pwd)"

die() { printf 'package.sh: %s\n' "$*" >&2; exit 1; }

[ $# -eq 3 ] || { sed -n '5,26p' "$0"; exit 2; }
bundle="$(cd "$1" && pwd)"
version="$2"
mkdir -p "$3"
out="$(cd "$3" && pwd)"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "bad version: $version"
{ [ -d "$bundle/lib" ] && [ -d "$bundle/data" ]; } || die "$bundle is not a Flutter Linux bundle"

# The runner binary is the only executable regular file at the bundle root.
mapfile -t exes < <(find "$bundle" -maxdepth 1 -type f -perm -u+x -printf '%f\n')
[ "${#exes[@]}" -eq 1 ] || die "expected one executable in $bundle, found: ${exes[*]:-none}"
exe="${exes[0]}"

# The architecture from the executable's ELF header (e_machine), not the host:
# a mismatched libmpv or appimagetool fails below instead of shipping.
case "$(od -An -tx1 -j18 -N2 "$bundle/$exe" | tr -d ' \n')" in
    3e00) arch=x86_64 ;;
    b700) arch=aarch64 ;;
    *) die "$bundle/$exe is neither an x86_64 nor an aarch64 ELF executable" ;;
esac
appimagetool_sha="APPIMAGETOOL_SHA256_$arch" runtime_sha="RUNTIME_SHA256_$arch"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Optional LGPL libmpv hook (PLAY-002): bundle a copy, never touch the input.
if [ -n "${PA_LIBMPV_DIR:-}${PA_LIBSMB2_DIR:-}" ]; then
    cp -a "$bundle" "$work/bundle" && bundle="$work/bundle"
fi
if [ -n "${PA_LIBMPV_DIR:-}" ]; then
    "$repo_root/tools/mpv/bundle.sh" linux "$PA_LIBMPV_DIR" "$bundle"
fi
# LGPL libsmb2 for SMB sources (LIB-019); pa-smb2 opens lib/libsmb2.so.7.
if [ -n "${PA_LIBSMB2_DIR:-}" ]; then
    "$repo_root/tools/libsmb2/bundle.sh" linux "$PA_LIBSMB2_DIR" "$bundle"
fi

# Flutter leaves the folder of the build machine in the RUNPATH of the plugins
# (/home/runner/...). On somebody's computer whoever owns such a folder could
# make the app load a library of theirs: every library looks next to itself.
# PA_RUNPATH=keep: a build that nobody gets, on a runner without patchelf.
if [ "${PA_RUNPATH:-}" != keep ]; then
command -v patchelf >/dev/null || die "patchelf is required (apt install patchelf)"
[ "$bundle" = "$work/bundle" ] || { cp -a "$bundle" "$work/bundle" && bundle="$work/bundle"; }
for lib in "$bundle"/lib/*.so*; do
    [ -f "$lib" ] && [ ! -L "$lib" ] || continue
    case "$(patchelf --print-rpath "$lib" 2>/dev/null || true)" in
        '' | '$ORIGIN') ;;
        *) patchelf --set-rpath '$ORIGIN' "$lib" ;;
    esac
done
fi

fetch() { # url sha256 dest
    local url="$1" sum="$2" dest="$3"
    if [ ! -f "$dest" ] || ! printf '%s  %s\n' "$sum" "$dest" | sha256sum -c --quiet - 2>/dev/null; then
        curl -fsSL --retry 3 -o "$dest.part" "$url"
        printf '%s  %s\n' "$sum" "$dest.part" | sha256sum -c --quiet - || die "checksum mismatch: $url"
        mv "$dest.part" "$dest"
    fi
}

# Licence payload shared by both formats.
add_docs() { # dest-dir
    local d="$1"
    mkdir -p "$d/licenses"
    cp "$repo_root/LICENSE" "$d/LICENSE"
    "$app_pkg/fetch-licences.sh" "$d/licenses"
    cp "$app_pkg/THIRD-PARTY-NOTICES.md" "$d/THIRD-PARTY-NOTICES.md"
    # Flutter collects the licences of the engine and every Dart package here.
    if [ -f "$bundle/data/flutter_assets/NOTICES.Z" ]; then
        gzip -dc "$bundle/data/flutter_assets/NOTICES.Z" > "$d/licenses/FLUTTER-NOTICES.txt"
    elif [ -f "$bundle/data/flutter_assets/NOTICES" ]; then
        cp "$bundle/data/flutter_assets/NOTICES" "$d/licenses/FLUTTER-NOTICES.txt"
    fi
}

# --- tar.gz ------------------------------------------------------------------
name="kinolune-${version}-linux-${arch}"
stage="$work/$name"
mkdir -p "$stage"
cp -a "$bundle/." "$stage/"
add_docs "$stage"
cp "$here/README-linux.txt" "$stage/README.txt"
tar --sort=name --owner=0 --group=0 --numeric-owner -C "$work" -czf "$out/$name.tar.gz" "$name"
printf 'wrote %s\n' "$out/$name.tar.gz"

# --- AppImage ----------------------------------------------------------------
tools="${PA_APPIMAGE_TOOLS:-$work/tools}"
mkdir -p "$tools"
fetch "$APPIMAGETOOL_BASE/appimagetool-$arch.AppImage" "${!appimagetool_sha}" "$tools/appimagetool-$arch"
fetch "$RUNTIME_BASE/runtime-$arch" "${!runtime_sha}" "$tools/runtime-$arch"
chmod +x "$tools/appimagetool-$arch"

appdir="$work/AppDir"
mkdir -p "$appdir/usr/lib/kinolune" "$appdir/usr/share/applications" \
    "$appdir/usr/share/icons" "$appdir/usr/share/doc/kinolune" "$appdir/usr/share/metainfo"
cp -a "$bundle/." "$appdir/usr/lib/kinolune/"
add_docs "$appdir/usr/share/doc/kinolune"
sed "s/@EXEC@/$exe/" "$here/AppRun" > "$appdir/AppRun"
chmod +x "$appdir/AppRun"
cp "$here/$APP_ID.desktop" "$appdir/$APP_ID.desktop"
cp "$here/$APP_ID.desktop" "$appdir/usr/share/applications/$APP_ID.desktop"
cp "$here/$APP_ID.svg" "$appdir/$APP_ID.svg"
# hicolor PNG 16…512, scalable and symbolic (logo v3, DSN-058; design/brand, `npm run brand:apply`).
cp -a "$here/icons/." "$appdir/usr/share/icons/"
ln -s "$APP_ID.svg" "$appdir/.DirIcon"
# AppStream metainfo (DSN-016, design/brand, `npm run brand:apply`): software centres and AppImageHub.
cp "$here/$APP_ID.metainfo.xml" "$appdir/usr/share/metainfo/$APP_ID.metainfo.xml"

appimage="$out/kinolune-${version}-${arch}.AppImage"
# appimagetool is itself an AppImage; extract-and-run avoids needing FUSE on CI.
APPIMAGE_EXTRACT_AND_RUN=1 ARCH=$arch VERSION="$version" \
    "$tools/appimagetool-$arch" --no-appstream --runtime-file "$tools/runtime-$arch" "$appdir" "$appimage"
chmod +x "$appimage"
printf 'wrote %s (%s)\n' "$appimage" "$APP_NAME"
