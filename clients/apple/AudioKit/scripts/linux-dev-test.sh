#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# MUS-016: run the AlphaAudioKit tests on Linux against the distro libmpv,
# for contributors without a Mac. Not a substitute for the Apple CI
# (scripts/test.sh): different mpv version, not our LGPL build.
#
# Usage (repo root, Docker; the repo is mounted read-only):
#   clients/apple/AudioKit/scripts/linux-dev-test.sh docker [swift test args]
# or inside a container/host with swift, libmpv-dev and ffmpeg:
#   clients/apple/AudioKit/scripts/linux-dev-test.sh run [swift test args]
#
# Assembles a temporary SwiftPM package (a `Libmpv` system module + the
# sources and tests of this package) and runs `swift test` with ffmpeg
# (PA_GAPLESS_FFMPEG), so the encoded albums and ReplayGain tests run too.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pkg="$(cd "$here/.." && pwd)"
image="${PA_SWIFT_IMAGE:-swift:6.1-noble}"

docker_run() {
  docker run --rm ${PA_DOCKER_NAME:+--name "$PA_DOCKER_NAME"} -v "$pkg:/src:ro" -w /tmp "$image" bash -c \
    "apt-get update -qq >/dev/null && \
     DEBIAN_FRONTEND=noninteractive apt-get install -y -qq libmpv-dev ffmpeg >/dev/null && \
     PA_AUDIOKIT_SRC=/src PA_LINUX_WORK=/tmp/audiokit /src/scripts/linux-dev-test.sh run $*"
}

run() {
  local src="${PA_AUDIOKIT_SRC:-$pkg}" p="${PA_LINUX_WORK:-${TMPDIR:-/tmp}/alphaaudiokit-linux}"
  rm -rf "$p"
  mkdir -p "$p/Sources/Libmpv" "$p/Tests"
  cat >"$p/Sources/Libmpv/shim.h" <<'H'
#include <mpv/client.h>
H
  cat >"$p/Sources/Libmpv/module.modulemap" <<'H'
module Libmpv [system] {
    header "shim.h"
    link "mpv"
    export *
}
H
  ln -s "$src/Sources/AlphaAudioKit" "$p/Sources/AlphaAudioKit"
  ln -s "$src/Tests/AlphaAudioKitTests" "$p/Tests/AlphaAudioKitTests"
  cat >"$p/Package.swift" <<'H'
// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "AlphaAudioKitLinux",
    targets: [
        .systemLibrary(name: "Libmpv", path: "Sources/Libmpv"),
        .target(name: "AlphaAudioKit", dependencies: ["Libmpv"], path: "Sources/AlphaAudioKit"),
        .testTarget(name: "AlphaAudioKitTests", dependencies: ["AlphaAudioKit"], path: "Tests/AlphaAudioKitTests"),
    ]
)
H
  cd "$p"
  PA_GAPLESS_FFMPEG="${PA_GAPLESS_FFMPEG:-$(command -v ffmpeg || true)}" swift test "$@"
}

case "${1:-}" in
  docker) shift; docker_run "$@" ;;
  run) shift; run "$@" ;;
  *) echo "usage: $0 docker|run [swift test args]" >&2; exit 2 ;;
esac
