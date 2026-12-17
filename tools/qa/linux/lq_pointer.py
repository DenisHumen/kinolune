#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
#
# QA-016 live runs on Linux: a virtual pointer that lives as long as the
# headless sway desktop of lq.sh. The headless seat has no input devices,
# and a one-shot virtual pointer (wlrctl) is gone before GTK binds it, so
# clicks never reach the app. This one speaks the Wayland wire protocol
# itself (no libwayland binding needed), creates one
# zwlr_virtual_pointer_v1 and reads commands from a FIFO:
#
#   move X Y          absolute position in output pixels
#   click [BUTTON]    left (default), right, middle, side, extra
#   down|up [BUTTON]  press or release only
#   scroll DY [DX]    wheel notches, positive is down / right
#
#   lq_pointer.py <fifo> <width> <height>
import os
import socket
import struct
import sys
import time

BUTTONS = {"left": 0x110, "right": 0x111, "middle": 0x112, "side": 0x113, "extra": 0x114}


def string(s):
    b = s.encode() + b"\0"
    return struct.pack("<I", len(b)) + b + b"\0" * (-len(b) % 4)


class Wire:
    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(path)
        self.next_id = 2

    def new_id(self):
        self.next_id += 1
        return self.next_id - 1

    def send(self, obj, opcode, payload=b""):
        self.sock.sendall(struct.pack("<II", obj, ((8 + len(payload)) << 16) | opcode) + payload)

    def read_events(self, until_sync):
        """Reads events up to the done event of the wl_callback until_sync."""
        buf = b""
        events = []
        while True:
            buf += self.sock.recv(65536)
            while len(buf) >= 8:
                obj, word = struct.unpack("<II", buf[:8])
                size = word >> 16
                if len(buf) < size:
                    break
                events.append((obj, word & 0xFFFF, buf[8:size]))
                buf = buf[size:]
                if obj == until_sync:
                    return events


def main():
    fifo, width, height = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    run = os.environ["XDG_RUNTIME_DIR"]
    w = Wire(os.path.join(run, os.environ.get("WAYLAND_DISPLAY", "wayland-0")))
    registry, cb = w.new_id(), w.new_id()
    w.send(1, 1, struct.pack("<I", registry))  # wl_display.get_registry
    w.send(1, 0, struct.pack("<I", cb))  # wl_display.sync
    globals_ = {}
    for obj, op, data in w.read_events(cb):
        if obj == registry and op == 0:
            name, ln = struct.unpack("<II", data[:8])
            iface = data[8:8 + ln - 1].decode()
            version = struct.unpack("<I", data[8 + ((ln + 3) & ~3):][:4])[0]
            globals_[iface] = (name, version)

    def bind(iface, version):
        name, _ = globals_[iface]
        oid = w.new_id()
        w.send(registry, 0, struct.pack("<I", name) + string(iface) + struct.pack("<II", version, oid))
        return oid

    seat = bind("wl_seat", 1)
    manager = bind("zwlr_virtual_pointer_manager_v1", 1)
    pointer = w.new_id()
    w.send(manager, 0, struct.pack("<II", seat, pointer))  # create_virtual_pointer
    cb = w.new_id()
    w.send(1, 0, struct.pack("<I", cb))
    w.read_events(cb)

    def now():
        return int(time.monotonic() * 1000) & 0xFFFFFFFF

    def frame():
        w.send(pointer, 4)

    def button(code, state):
        w.send(pointer, 2, struct.pack("<III", now(), code, state))
        frame()

    if not os.path.exists(fifo):
        os.mkfifo(fifo)
    print("ready", flush=True)
    while True:
        with open(fifo) as f:
            for line in f:
                parts = line.split()
                if not parts:
                    continue
                cmd, args = parts[0], parts[1:]
                if cmd == "move":
                    x, y = int(args[0]), int(args[1])
                    w.send(pointer, 1, struct.pack("<IIIII", now(), x, y, width, height))
                    frame()
                elif cmd in ("click", "down", "up"):
                    code = BUTTONS.get(args[0] if args else "left", 0x110)
                    if cmd in ("click", "down"):
                        button(code, 1)
                    if cmd == "click":
                        time.sleep(0.05)
                    if cmd in ("click", "up"):
                        button(code, 0)
                elif cmd == "scroll":
                    dy = int(args[0])
                    dx = int(args[1]) if len(args) > 1 else 0
                    for axis, notches in ((0, dy), (1, dx)):
                        if notches:
                            w.send(pointer, 5, struct.pack("<I", 0))  # axis_source wheel
                            w.send(pointer, 7, struct.pack("<IIii", now(), axis, notches * 15 * 256, notches))
                            frame()
                time.sleep(0.02)


if __name__ == "__main__":
    main()
