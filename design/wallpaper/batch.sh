#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Renders the previews one after another and gives the video card back when somebody
# else needs it. Run it on the machine with the card, from the folder that holds src/.
# batch.sh BLENDER OUT [LOOK…]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
blender=$1 out=$2; shift 2
free() { nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits; }
render() {
  for _ in 1 2 3; do
    while [ "$(free)" -lt 5000 ]; do echo "waiting for the card"; sleep 60; done
    "$blender" --background --factory-startup --python-exit-code 1 --python "$here/scene.py" -- "$@" &
    local pid=$! rc=0 stopped=
    while kill -0 $pid 2>/dev/null; do
      if [ "$(free)" -lt 1200 ]; then echo "the card is short of memory, stopping"; kill $pid; stopped=1; fi
      sleep 2
    done
    wait $pid || rc=$?
    [ -z "$stopped" ] && return $rc
  done
  return 75
}
render --rays --denoise --frames 0:720:6 --height 360 --samples 8192 --out "$out/rays"
[ $# -gt 0 ] || set -- graphite violet silver
for look in "$@"; do
  render --look "$look" --frames 0:720 --height 720 --samples 1024 --out "$out/$look"
done
