#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# SPDX SBOM of an app release (PKG-001): the Rust crates (Cargo.lock of the
# workspace) and the Dart packages (pubspec.lock of the app) that the apps are
# built from. Native libraries built by us (libmpv, FFmpeg, libsmb2) are
# listed with their sources in kinolune-<v>-third-party.tar instead.
#   SYFT=/path/to/syft tools/release/sbom.sh VERSION OUTPUT.spdx.json
set -euo pipefail

VERSION="${1:?version required}"
OUT="${2:?output file required}"
SYFT="${SYFT:-syft}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

src="$(mktemp -d)"
trap 'rm -rf "$src"' EXIT
mkdir -p "$src/core" "$src/app"
cp "$ROOT/Cargo.lock" "$src/core/Cargo.lock"
cp "$ROOT/clients/flutter/app/pubspec.lock" "$src/app/pubspec.lock"

"$SYFT" scan "dir:$src" --quiet \
    --source-name kinolune --source-version "$VERSION" \
    -o "spdx-json=$OUT"

python3 -I - "$OUT" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
pkgs = doc.get("packages", [])
kinds = {ref.get("referenceLocator", "").split("/")[0]
         for p in pkgs for ref in p.get("externalRefs", [])
         if ref.get("referenceType") == "purl"}
print(f"SBOM: {len(pkgs)} packages ({', '.join(sorted(kinds))})")
if len(pkgs) < 100 or not {"pkg:cargo", "pkg:pub"} <= kinds:
    sys.exit("SBOM looks incomplete: expected Rust crates and Dart packages")
PY
