#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# PLAY-020: an unprotected DVD made from nothing, for the virtual drive of vm-disc.sh.
#   distro/tests/make-dvd.sh OUT.iso [VOLUME_NAME]
# Runs in a container (ENGINE): three minutes of a test picture, two sound tracks, chapters.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"
out="$(realpath -m "$1")"
mkdir -p "$(dirname "${out}")"
"${ENGINE}" run --rm -i -v "$(dirname "${out}"):/out" -e NAME="${2:-KINOLUNE_TEST}" -e OUT="$(basename "${out}")" \
    -e OWNER="$(id -u):$(id -g)" "${DVD_IMAGE:-registry.fedoraproject.org/fedora:45}" bash -s <<'IN'
set -euo pipefail
dnf -yq install ffmpeg-free dvdauthor genisoimage >/dev/null 2>&1 || { echo "packages were not installed" >&2; exit 1; }
mkdir /w && cd /w
ffmpeg -nostdin -v error -f lavfi -i testsrc2=size=720x576:rate=25 -f lavfi -i sine=440 -f lavfi -i sine=660 \
    -map 0:v -map 1:a -map 2:a -t 180 -target pal-dvd -b:v 1500k -c:a ac3 -ar 48000 -ac 2 film.mpg
export VIDEO_FORMAT=PAL
cat > dvd.xml <<'X'
<dvdauthor><vmgm/><titleset><titles><audio lang="en"/><audio lang="uk"/>
<pgc><vob file="film.mpg" chapters="0,1:00,2:00"/></pgc></titles></titleset></dvdauthor>
X
dvdauthor -o disc -x dvd.xml 2>/dev/null
genisoimage -quiet -dvd-video -V "${NAME}" -o "/out/${OUT}" disc
chown "${OWNER}" "/out/${OUT}"
IN
[[ -s "${out}" ]] || die "no disc was made"
