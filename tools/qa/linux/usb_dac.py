#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""A USB DAC that exists only as this program (MUS-010).

The kernel gets it through usbip (vhci_hcd), so snd-usb-audio, ALSA and the sound
server are the real ones, and every byte they send is written down:

    modprobe vhci_hcd snd-usb-audio
    usb_dac.py DIR            # as root; a file DIR/unplug pulls the plug

UAC2, high speed, stereo, 24 bits, 44.1 to 384 kHz, adaptive: no feedback is needed.
DIR/<n>-<rate>.raw is one opening of the stream: samples as on the wire, 3 bytes each.
Only for a virtual machine: a driver that is misled takes the kernel with it.
"""
import heapq
import os
import socket
import struct
import sys
import time

RATES = [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000]
VHCI = "/sys/devices/platform/vhci_hcd.0"


def desc(*b):
    return bytes([len(b) + 1, *b])


def u16(n):
    return n & 255, n >> 8


CLOCK, IN, OUT = 1, 2, 3
units = (
    desc(0x24, 0x0A, CLOCK, 3, 7, 0, 0)  # programmable, its rate and its lock can be read
    + desc(0x24, 0x02, IN, *u16(0x0101), 0, CLOCK, 2, 3, 0, 0, 0, 0, 0, 0, 0)
    + desc(0x24, 0x03, OUT, *u16(0x0302), 0, IN, CLOCK, 0, 0, 0)
)
body = (
    desc(0x0B, 0, 2, 1, 0, 0x20, 0)
    + desc(4, 0, 0, 0, 1, 1, 0x20, 0)
    + desc(0x24, 1, *u16(0x0200), 8, *u16(9 + len(units)), 0)
    + units
    + desc(4, 1, 0, 0, 1, 2, 0x20, 0)
    + desc(4, 1, 1, 1, 1, 2, 0x20, 0)
    + desc(0x24, 1, IN, 0, 1, 1, 0, 0, 0, 2, 3, 0, 0, 0, 0)
    + desc(0x24, 2, 1, 3, 24)
    + desc(5, 0x01, 0x09, *u16(384), 1)
    + desc(0x25, 1, 0, 0, 0, *u16(0))
)
CONFIG = desc(2, *u16(9 + len(body)), 2, 1, 0, 0x80, 50) + body
DEVICE = desc(1, *u16(0x0200), 0xEF, 2, 1, 64, *u16(0x1209), *u16(0x0001), *u16(0x0100), 1, 2, 3, 1)
STRINGS = ["", "Kinolune", "Test DAC", "0001"]


class Dac:
    def __init__(self, folder):
        self.folder, self.rate, self.file, self.count = folder, 48000, None, 0

    def stream(self, on):
        if self.file:
            self.file.close()
        self.file = None
        if on:
            self.count += 1
            self.file = open(f"{self.folder}/{self.count:03}-{self.rate}.raw", "wb", buffering=0)

    def control(self, setup, data):
        """The answer, or None for a stall."""
        kind, req, value, index, length = struct.unpack("<BBHHH", setup)
        if kind & 0x60 == 0:
            if req == 6:
                what, n = value >> 8, value & 255
                if what == 1:
                    return DEVICE[:length]
                if what == 2:
                    return CONFIG[:length]
                if what == 3 and n < len(STRINGS):
                    text = b"\x09\x04" if n == 0 else STRINGS[n].encode("utf-16-le")
                    return desc(3, *text)[:length]
                return None
            if req == 11 and index == 1:
                self.stream(value == 1)
            return {0: b"\0\0", 8: b"\1", 10: b"\0"}.get(req, b"")[:length]
        entity, control = index >> 8, value >> 8
        if kind & 0x60 != 0x20 or entity != CLOCK:
            return None
        if kind & 0x80 == 0:
            if control == 1 and req == 1:
                self.rate = struct.unpack("<I", data)[0]
                return b""
            return None
        if control == 1 and req == 1:
            return struct.pack("<I", self.rate)[:length]
        if control == 1 and req == 2:
            return (struct.pack("<H", len(RATES)) + b"".join(struct.pack("<III", r, r, 0) for r in RATES))[:length]
        if control == 2 and req == 1:
            return b"\1"[:length]
        return None


def serve(s, dac):
    def read(n):
        out = b""
        while len(out) < n:
            part = s.recv(n - len(out))
            if not part:
                raise EOFError
            out += part
        return out

    def reply(seq, status, actual, packets=0, frame=0, tail=b""):
        s.sendall(struct.pack(">5I5i8x", 3, seq, 0, 0, 0, status, actual, frame, packets, 0) + tail)

    due, free = [], 0.0  # answers to sound, at the time it would have sounded
    while True:
        now = time.monotonic()
        while due and due[0][0] <= now:
            _, seq, args = heapq.heappop(due)
            reply(seq, *args)
        if os.path.exists(f"{dac.folder}/unplug"):
            return
        s.settimeout(max(due[0][0] - now, 0.0001) if due else 0.2)
        try:
            first = s.recv(1)
        except TimeoutError:
            continue
        s.settimeout(None)
        if not first:
            return
        head = first + read(47)
        command, seq, _, direction, ep = struct.unpack(">5I", head[:20])
        if command == 2:
            gone = struct.unpack(">I", head[20:24])[0]
            there = [x for x in due if x[1] == gone]
            due = [x for x in due if x[1] != gone]
            heapq.heapify(due)
            s.sendall(struct.pack(">5Ii24x", 4, seq, 0, 0, 0, -104 if there else 0))
            continue
        _, size, frame, packets, interval = struct.unpack(">5i", head[20:40])
        data = read(size) if direction == 0 else b""
        if ep == 0:
            answer = dac.control(head[40:48], data)
            if answer is None:
                reply(seq, -32, 0)
            else:
                reply(seq, 0, len(answer) if direction else size, tail=answer if direction else b"")
            continue
        ends, tail = [struct.unpack(">4I", read(16)) for _ in range(packets)], b""
        for at, length, _, _ in ends:
            if dac.file:
                dac.file.write(data[at : at + length])
            tail += struct.pack(">4I", at, length, length, 0)
        free = max(free, now) + packets * max(interval, 1) * 125e-6
        heapq.heappush(due, (free, seq, (0, sum(e[1] for e in ends), packets, frame, tail)))


def main():
    dac = Dac(sys.argv[1])
    os.makedirs(sys.argv[1], exist_ok=True)
    door = socket.create_server(("127.0.0.1", 0))
    kernel = socket.create_connection(door.getsockname())
    ours, _ = door.accept()
    for x in (kernel, ours):
        x.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    with open(f"{VHCI}/attach", "w") as f:
        f.write(f"0 {kernel.fileno()} 65538 3")  # port, socket, device id, high speed
    kernel.close()
    print("plugged in", flush=True)
    try:
        serve(ours, dac)
    except EOFError:
        pass


if __name__ == "__main__":
    main()
