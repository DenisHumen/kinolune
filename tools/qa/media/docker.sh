#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Generates the synthetic samples in a Debian 13 container: its FFmpeg has every
# encoder and the `dovi_rpu` filter (>= 7.1). For machines whose FFmpeg is older
# (the CI runners) or lacks something (Windows). GPL encoders stay in the
# container; only the samples come out.
#
#   tools/qa/media/docker.sh <out dir> [generate.py arguments…]
set -euo pipefail

IMAGE="debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979"
[ $# -ge 1 ] || { sed -n '3,11p' "$0"; exit 2; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$1"
out="$(cd "$1" && pwd)"
shift
# Docker of Windows takes C:/… paths, and Git Bash must leave the others alone.
if command -v cygpath >/dev/null; then here="$(cygpath -m "$here")"; out="$(cygpath -m "$out")"; fi

MSYS_NO_PATHCONV=1 docker run --rm -v "$here:/src:ro" -v "$out:/out" "$IMAGE" sh -euc '
    apt-get update -qq >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
        ffmpeg python3 cargo ca-certificates fonts-dejavu-core >/dev/null 2>&1
    # The checkout stays clean: hdrmeta builds in the copy.
    mkdir /work && cp -r /src/*.py /src/manifest.toml /src/hdrmeta /work/
    cd /work && status=0
    python3 generate.py --out /out "$@" || status=$?
    [ "$status" != 0 ] || python3 verify.py --root /out || status=$?
    chown -R "$(stat -c %u:%g /out)" /out/synthetic
    exit "$status"
' sh "$@"
