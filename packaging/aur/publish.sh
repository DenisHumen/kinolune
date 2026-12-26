#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Pushes a tested package to the AUR (PKG-004). For the owner of the AUR
# account: the SSH key of the account must be loaded.
#
#   publish.sh <dir with PKGBUILD and .SRCINFO>
#
# The folder is the workflow artifact `aur-<version>` of the release
# (kinolune-bin) or packaging/aur/kinolune-git after test.sh. Does nothing
# when the AUR already has these files.
#
# Env: PA_AUR_REMOTE  base of the repositories
#                     (default ssh://aur@aur.archlinux.org; tests use a folder).
set -euo pipefail

die() { printf 'publish.sh: %s\n' "$*" >&2; exit 1; }
[ $# -eq 1 ] || { sed -n '4,15p' "$0" >&2; exit 2; }
[ -f "$1/PKGBUILD" ] && [ -f "$1/.SRCINFO" ] || die "$1 has no PKGBUILD and .SRCINFO (run test.sh first)"
name="$(sed -n 's/^pkgname = //p' "$1/.SRCINFO")"
version="$(sed -n 's/^[[:space:]]*pkgver = //p' "$1/.SRCINFO")"
case "$name" in kinolune-bin | kinolune-git) ;; *) die "unknown package: $name" ;; esac
grep -qx "pkgver=$version" "$1/PKGBUILD" || die ".SRCINFO ($version) is not of this PKGBUILD"
! grep -q '@[A-Z0-9_]*@' "$1/PKGBUILD" || die "the PKGBUILD is a template"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git clone -q "${PA_AUR_REMOTE:-ssh://aur@aur.archlinux.org}/$name.git" "$work/repo"
cp "$1/PKGBUILD" "$1/.SRCINFO" "$work/repo/"
cd "$work/repo"
git add PKGBUILD .SRCINFO
if git diff --cached --quiet; then
    echo "$name $version is already there"
    exit 0
fi
git commit -q -m "$name $version"
# The AUR accepts only this branch.
git push -q origin HEAD:master
echo "pushed $name $version"
