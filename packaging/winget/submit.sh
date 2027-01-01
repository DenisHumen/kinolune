#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Sends the manifests of a release to microsoft/winget-pkgs (PKG-006): a pull
# request from the GitHub account of the owner. Only by hand, only for the owner.
#
#   submit.sh <folder with Kinolune.Kinolune*.yaml>            # shows, sends nothing
#   KINOLUNE_WINGET_SUBMIT=on submit.sh <folder>               # opens the pull request
#
# The folder is `manifests/k/Kinolune/…/<version>` of the workflow artifact
# `winget-<version>`. Needs wingetcreate (winget install Microsoft.WingetCreate);
# it asks for the GitHub sign-in itself, or takes WINGET_CREATE_GITHUB_TOKEN.
#
# Env: WINGETCREATE  the program (default: wingetcreate from PATH).
set -euo pipefail

die() { printf 'submit.sh: %s\n' "$*" >&2; exit 1; }
[ $# -eq 1 ] || { sed -n '4,16p' "$0" >&2; exit 2; }
dir="$1"
installer="$(find "$dir" -maxdepth 1 -name 'Kinolune.Kinolune*.installer.yaml')"
[ -f "$installer" ] || die "no manifest of Kinolune in $dir"
name="$(basename "$installer" .installer.yaml)"
for part in "$name" "$name.locale.en-US" "$name.locale.ru-RU" "$name.locale.uk-UA"; do
    [ -f "$dir/$part.yaml" ] || die "$part.yaml is missing"
done
version="$(sed -n 's/^PackageVersion: "\(.*\)"$/\1/p' "$installer")"
[ -n "$version" ] || die "no version in $installer"
title="New version: $name version $version"

cat "$installer"
if [ "${KINOLUNE_WINGET_SUBMIT:-off}" != on ]; then
    echo
    echo "Would open «$title» in microsoft/winget-pkgs; nothing was sent."
    echo "To send it: KINOLUNE_WINGET_SUBMIT=on $0 $dir"
    exit 0
fi
tool="${WINGETCREATE:-wingetcreate}"
command -v "$tool" >/dev/null || die "no wingetcreate: winget install Microsoft.WingetCreate"
command -v cygpath >/dev/null && dir="$(cygpath -m "$dir")"
"$tool" submit --prtitle "$title" "$dir"
