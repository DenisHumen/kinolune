#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Every APK is signed with the certificate of the published releases (PKG-009).
#
#   check-update-cert.sh <apk>...
#
# Android installs a version over the previous one, and keeps its data, only
# when both have the same certificate. A lost or replaced keystore secret
# would give a release that every user has to uninstall first, so the
# fingerprint of the certificate (public, the same in every published APK) is
# pinned in release-cert.sha256 next to this script.
#
# Needs apksigner: from ANDROID_HOME (build-tools), else from PATH.
# PA_ANDROID_CERT_FILE replaces the pinned file (tests).
set -euo pipefail

die() { printf 'check-update-cert.sh: %s\n' "$*" >&2; exit 1; }
[ $# -ge 1 ] || { sed -n '4,17p' "$0" >&2; exit 2; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pin_file="${PA_ANDROID_CERT_FILE:-$here/release-cert.sha256}"
pin="$(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$pin_file" | sed '/^$/d')"
[[ "$pin" =~ ^[0-9a-f]{64}$ ]] || die "$pin_file must hold one lowercase SHA-256"

signer=apksigner
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -n "$sdk" ] && [ -d "$sdk/build-tools" ]; then
    signer="$(find "$sdk/build-tools" -mindepth 2 -maxdepth 2 -name apksigner | sort -V | tail -n1)"
fi
command -v "$signer" >/dev/null || die "apksigner not found"

bad=0
for apk in "$@"; do
    [ -f "$apk" ] || die "no such file: $apk"
    out="$("$signer" verify --print-certs "$apk")" || die "$apk: the signature does not verify"
    certs="$(sed -nE 's/^.*certificate SHA-256 digest: ([0-9a-f]{64})$/\1/p' <<<"$out" | sort -u)"
    if [ "$certs" = "$pin" ]; then
        printf 'ok: %s\n' "$(basename "$apk")"
    else
        printf '::error::%s is not signed with the release certificate: it cannot be installed over a published version (got %s, expected %s)\n' \
            "$(basename "$apk")" "${certs:-no certificate}" "$pin"
        bad=1
    fi
done
exit "$bad"
