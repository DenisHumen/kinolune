#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Our server works for others too (CI-023): a check waits until there is room,
# up to an hour. /proc shows the whole computer, also inside a container.
set -euo pipefail
need_gb="${ROOM_GB:-16}" need_idle="${ROOM_IDLE:-10}" need_disk="${ROOM_DISK:-180}"

free_gb() { awk '/^MemAvailable/ {print int($2 / 1048576)}' /proc/meminfo; }
# Below 150 GiB the watchdog of the runners stops the check; it needs up to 30.
disk_gb() { df --output=avail -BG / | tail -1 | tr -dc 0-9; }
cpu() { awk '/^cpu / {t = 0; for (i = 2; i <= 9; i++) t += $i; print t, $5 + $6}' /proc/stat; }
idle() {
  local t0 i0 t1 i1
  read -r t0 i0 < <(cpu)
  sleep 5
  read -r t1 i1 < <(cpu)
  echo $(((i1 - i0) * 100 / (t1 - t0)))
}

for try in $(seq 0 120); do
  gb="$(free_gb)" pct="$(idle)" disk="$(disk_gb)"
  if [ "$gb" -ge "$need_gb" ] && [ "$pct" -ge "$need_idle" ] && [ "$disk" -ge "$need_disk" ]; then
    echo "room: $gb GiB of memory, $disk GiB of disk, $pct % of the processor idle"
    exit 0
  fi
  [ $((try % 10)) = 0 ] && echo "waiting: $gb GiB of memory, $disk GiB of disk, $pct % of the processor idle"
  sleep 25
done
# Without memory the build would be killed, or kill a neighbour. A busy
# processor only makes it slow: our share of it is the smaller one.
[ "$gb" -ge "$need_gb" ] || { echo "::error::the server has no memory to spare: $gb GiB"; exit 1; }
[ "$disk" -ge 160 ] || { echo "::error::the server has no disk to spare: $disk GiB"; exit 1; }
echo "::warning::the server is busy, the check will be slow"
