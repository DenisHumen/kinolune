#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Discs with a picture for live checks (PLAY-017): a Blu-ray image with two
# angles, one with a single clip, one with a menu (PLAY-018), a Blu-ray
# folder and a DVD image. The film is red, angle 1 green, angle 2 blue, each
# with a running clock; 3 audio and 2 PGS subtitle streams without languages,
# as on a real disc.
#
#   tools/qa/media/discs.sh OUT_DIR        # needs ffmpeg, python3 and cargo
set -euo pipefail

[ $# -eq 1 ] || { sed -n '4,11p' "$0" >&2; exit 2; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$1"
out="$(cd "$1" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

python3 - "$here" "$tmp" <<'P'
import pathlib, sys
sys.path.insert(0, sys.argv[1])
import pgs
events = [(s + 0.5, s + 4.5) for s in range(0, 60, 5)]
out = pathlib.Path(sys.argv[2])
pgs.write_sup(out / "subs.sup", events, (1280, 720))
pgs.write_sup(out / "dvd.sup", events, (720, 576))
P

clip() { # NAME COLOUR SECONDS
    local tone=(); for f in 440 550 660; do tone+=(-f lavfi -i "sine=f=$f:d=$3"); done
    ffmpeg -v error -y -f lavfi -i "color=c=$2:s=1280x720:r=24:d=$3" "${tone[@]}" \
        -i "$tmp/subs.sup" -i "$tmp/subs.sup" \
        -vf "drawbox=x='mod(t*60\,1200)':y=600:w=80:h=40:c=white:t=fill" \
        -map 0:v -map 1:a -map 2:a -map 3:a -map 4:s -map 5:s \
        -c:v libx264 -preset veryfast -g 24 -pix_fmt yuv420p -c:a ac3 -b:a 192k -c:s copy \
        -streamid 0:0x1011 -streamid 1:0x1100 -streamid 2:0x1101 -streamid 3:0x1102 \
        -streamid 4:0x1200 -streamid 5:0x1201 \
        -mpegts_m2ts_mode 1 -output_ts_offset 600 -t "$3" -f mpegts "$tmp/$1.m2ts"
}
clip film red 180
clip angle1 lime 60
clip angle2 blue 60
clip extra yellow 150
clip logo white 4
clip menu gray 10
ffmpeg -v error -y -f lavfi -i "testsrc2=s=720x576:r=25:d=180" \
    -f lavfi -i "sine=f=440:d=180" -f lavfi -i "sine=f=660:d=180" -i "$tmp/dvd.sup" \
    -map 0:v -map 1:a -map 2:a -map 3:s -c:s dvdsub -s 720x576 \
    -target pal-dvd -t 180 -f vob "$tmp/film.vob"

cargo run --quiet --release --manifest-path "$here/../../../Cargo.toml" \
    -p pa-catalog --example disc_image -- "$tmp" "$out"
ls -la "$out"
