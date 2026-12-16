#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# A small library of made-up titles in folder $1: Films (two films, one series), Music, Empty.
set -eu
mk() { mkdir -p "$(dirname "$1")"; head -c "$2" /dev/urandom > "$1"; }
mk "$1/Films/Paper Lanterns Over Vetrova (2019).mkv" 300000
mk "$1/Films/The Quiet Harbour of Ilmen (2021)/The.Quiet.Harbour.of.Ilmen.2021.1080p.mkv" 250000
mk "$1/Films/Northern Tram Depot/Season 1/Northern.Tram.Depot.S01E01.mkv" 200000
mk "$1/Music/Tin Orchard/Slow Bridges/01 Morning Ferry.flac" 120000
mkdir -p "$1/Empty"
chmod -R a+rX "$1"
