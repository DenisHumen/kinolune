#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The version of an image from main (BUG-428): <version>+<build>.
#   distro/scripts/os-version.sh RUN       -> 0.1.0-alpha.1+45.20261230.1700
#
# The part before "+" is the version people see everywhere: distro/version.txt, kept by
# release-please. The part after it is the build: the Fedora release, the day and the run.
# An image tag cannot hold "+", so the tag in the registry is the build alone.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

run="${1:?number of the run required}"
[[ "${run}" =~ ^[0-9a-z]+$ ]] || die "bad run '${run}'"
release="$(cat "${DISTRO_DIR}/version.txt")"
[[ "${release}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9a-z.]+)?$ ]] || die "bad version '${release}' in distro/version.txt"
base="$(sed -n 's|^ARG BASE_IMAGE=.*fedora-bootc:\([0-9]*\)@.*|\1|p' "${DISTRO_DIR}/Containerfile")"
[[ -n "${base}" ]] || die "no Fedora release in distro/Containerfile"
printf '%s+%s.%s.%s\n' "${release}" "${base}" "$(date -u +%Y%m%d)" "${run}"
