#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Looks for a Kinolune server announcement over mDNS (SRV-020 tests).

    python3 -I mdns-probe.py [service] [seconds]

Sends PTR queries for _projectalpha._tcp.local to 224.0.0.251:5353 and waits
for an answer naming the service. Standard library only, so it runs in a bare
python image next to the server. Exit 0 when found, 1 when not.
"""
import socket
import struct
import sys
import time

service = sys.argv[1] if len(sys.argv) > 1 else "_projectalpha._tcp.local"
deadline = time.monotonic() + (float(sys.argv[2]) if len(sys.argv) > 2 else 15)
GROUP, PORT = "224.0.0.251", 5353


def qname(name):
    out = b""
    for label in name.rstrip(".").split("."):
        out += bytes([len(label)]) + label.encode()
    return out + b"\x00"


# id 0, standard query, one question: PTR, class IN with the unicast-response bit.
query = struct.pack("!6H", 0, 0, 1, 0, 0, 0) + qname(service) + struct.pack("!2H", 12, 0x8001)
needle = qname(service)[:-1]

sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
if hasattr(socket, "SO_REUSEPORT"):
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
sock.bind(("", PORT))
sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton(GROUP) + socket.inet_aton("0.0.0.0"))
sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255)
sock.settimeout(1.0)

while time.monotonic() < deadline:
    sock.sendto(query, (GROUP, PORT))
    end = min(deadline, time.monotonic() + 1.0)
    while time.monotonic() < end:
        try:
            data, peer = sock.recvfrom(9000)
        except socket.timeout:
            break
        flags = struct.unpack("!H", data[2:4])[0] if len(data) >= 12 else 0
        answers = struct.unpack("!H", data[6:8])[0] if len(data) >= 12 else 0
        if flags & 0x8000 and answers and needle in data:
            print(f"OK: {service} announced by {peer[0]}")
            sys.exit(0)
print(f"FAIL: no mDNS answer for {service}", file=sys.stderr)
sys.exit(1)
