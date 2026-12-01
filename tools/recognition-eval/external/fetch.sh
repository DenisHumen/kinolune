#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# META-023: fetch the test cases of other open-source filename parsers at
# pinned commits into a git-ignored cache. The files are never committed:
# guessit's suites are LGPL-3.0, anitomy's data is MPL-2.0 (ADR NNNN).
#
#   tools/recognition-eval/external/fetch.sh [CACHE_DIR]
#
# Default cache: tools/recognition-eval/external/.cache. Every file is checked
# against its SHA-256; a mismatch is an error.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cache="${1:-$here/.cache}"

GUESSIT_REV=6eb95dc39931a96c0573b387a04ec3db9eb655b3
ANITOMY_REV=8498b538f5ddeedaef1b3fa5ad4bf6d67dd67d35

# name|url|sha256
files=(
  "guessit-episodes.yml|https://raw.githubusercontent.com/guessit-io/guessit/$GUESSIT_REV/guessit/test/episodes.yml|719f2220c2831caae0745d3d8779fb3138e6758a00e271add6b4ff7476792c1e"
  "guessit-movies.yml|https://raw.githubusercontent.com/guessit-io/guessit/$GUESSIT_REV/guessit/test/movies.yml|56341fd9858e6dad518fa45180daf7a05d965833b416c86475f7ec11fea45c4e"
  "guessit-various.yml|https://raw.githubusercontent.com/guessit-io/guessit/$GUESSIT_REV/guessit/test/various.yml|2aff901f86e2902b9d181ad287338f52f32ccf0e6f4ace94f9acf88f6c211a79"
  "anitomy-data.json|https://raw.githubusercontent.com/erengy/anitomy/$ANITOMY_REV/test/data.json|d472b6d69725fa11d1176229e6e11a3722f1443ecf6d8317b002dac423b67f03"
)

mkdir -p "$cache"
for entry in "${files[@]}"; do
  IFS='|' read -r name url sum <<<"$entry"
  dest="$cache/$name"
  if [ ! -f "$dest" ] || ! echo "$sum  $dest" | sha256sum --check --status; then
    curl --fail --silent --show-error --location --retry 3 --output "$dest.part" "$url"
    mv "$dest.part" "$dest"
  fi
  echo "$sum  $dest" | sha256sum --check --quiet
done
echo "guessit@${GUESSIT_REV:0:12} anitomy@${ANITOMY_REV:0:12} → $cache"
