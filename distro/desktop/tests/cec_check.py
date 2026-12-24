#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""DIST-042: a TV remote over a virtual HDMI-CEC pair (kernel module vivid).

Runs as root in the test VM after `modprobe vivid`. The adapter of the virtual
HDMI output is the computer (kinolune-cec@.service gave it an address), the one
of the input plays the TV and presses the keys of its remote.
"""

import glob
import os
import re
import select
import struct
import subprocess
import sys
import time

# Remote key of cec-ctl -> key code of the kernel (input-event-codes.h).
KEYS = {"up": 103, "down": 108, "left": 105, "right": 106, "select": 28, "back": 1}
EVENT = struct.Struct("llHHi")


def ctl(device: str, *args: str) -> str:
    cmd = ["cec-ctl", f"--device={device}", *args]
    return subprocess.run(cmd, capture_output=True, text=True, check=False).stdout


def main() -> int:
    subprocess.run(["udevadm", "settle"], check=False)
    time.sleep(3)
    nodes = sorted(glob.glob("/dev/cec*"))
    names = {n: ctl(n) for n in nodes}
    tv = next(n for n in nodes if re.search(r"Adapter Name\s*: .*(cap|vid-cap)", names[n]))
    pc = next(n for n in nodes if n != tv)
    if "Playback" not in names[pc]:
        print(names[pc])
        sys.exit(f"{pc} did not join the bus as a playback device")
    unit = f"kinolune-cec@{os.path.basename(tv)}.service"
    subprocess.run(["systemctl", "stop", unit], check=False)
    ctl(tv, "--tv")
    # Plug the cable in: only now the computer learns its place on the bus, as
    # with a TV that is turned on later. The kernel takes the address by itself.
    for video in glob.glob("/dev/video*"):
        plug = ["v4l2-ctl", f"--device={video}", "--set-ctrl=hdmi_000_0_is_connected_to=2"]
        subprocess.run(plug, capture_output=True, check=False)
    time.sleep(3)
    address = re.search(r"Logical Address\s*: (\d+)", ctl(pc))
    if not address:
        print(ctl(pc))
        sys.exit("no logical address after the cable was plugged in")
    inputs = {}
    for path in glob.glob("/sys/class/input/event*/device/phys"):
        inputs[open(os.open(f"/dev/input/{path.split('/')[4]}", os.O_RDONLY), "rb", buffering=0)] = path
    failed = 0
    for name, code in KEYS.items():
        ctl(tv, "--to", address.group(1), "--user-control-pressed", f"ui-cmd={name}")
        ctl(tv, "--to", address.group(1), "--user-control-released")
        seen, end = set(), time.monotonic() + 1.5
        while time.monotonic() < end:
            for f in select.select(list(inputs), [], [], 0.2)[0]:
                data = f.read(EVENT.size)
                _, _, kind, key, value = EVENT.unpack(data)
                if kind == 1 and value == 1:
                    seen.add(key)
        print(f"{name}: expected {code}, seen {sorted(seen)}")
        failed += code not in seen
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
