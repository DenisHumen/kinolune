#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Install sccache and cargo-nextest for the current user (no sudo) into
# ~/.cargo/bin from crates.io, at the versions pinned below. Idempotent:
# a tool already at the pinned version is skipped.
#
#   nice tools/dev/install-build-tools.sh
set -euo pipefail

SCCACHE_VERSION=0.20.1
NEXTEST_VERSION=0.9.152
JOBS=${KINOLUNE_JOBS:-8}

have() { command -v "$1" >/dev/null 2>&1 && "$1" --version 2>/dev/null | grep -q "$2"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if ! have sccache "$SCCACHE_VERSION"; then
  CARGO_TARGET_DIR=$tmp cargo install --locked -j "$JOBS" sccache --version "$SCCACHE_VERSION"
fi
if ! have cargo-nextest "$NEXTEST_VERSION"; then
  CARGO_TARGET_DIR=$tmp cargo install --locked -j "$JOBS" cargo-nextest --version "$NEXTEST_VERSION"
fi
sccache --version
cargo-nextest --version | head -1
