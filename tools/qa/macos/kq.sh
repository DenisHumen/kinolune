#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# QA-018: builds kq.swift once and runs it. See README.md.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bin="${KINOLUNE_QA_DIR:-$HOME/Library/Caches/kinolune-qa}/kq"
if [[ ! -x "$bin" || "$here/kq.swift" -nt "$bin" ]]; then
  mkdir -p "$(dirname "$bin")"
  swiftc -O -suppress-warnings -o "$bin" "$here/kq.swift"
fi
exec "$bin" "$@"
