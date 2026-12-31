#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Answers one question on the serial console of a test VM (vm-install.sh, DIST-022).

serial_answer.py SOCKET TIMEOUT WAIT PATTERN ANSWER: reads the console until PATTERN, waits
WAIT seconds at the question, types ANSWER and Enter, and reads on for a moment.
"""
import re
import socket
import sys
import time

path, timeout, pause, pattern, answer = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), re.compile(sys.argv[4]), sys.argv[5]
s = socket.socket(socket.AF_UNIX)
s.connect(path)
s.settimeout(1)
seen, end = "", time.time() + timeout


def read():
    global seen
    try:
        data = s.recv(65536)
    except socket.timeout:
        return
    if not data:
        sys.exit("the console is gone")
    seen += data.decode("utf-8", "replace")


while not pattern.search(seen):
    if time.time() > end:
        sys.exit("no question on the console; the last output:\n" + seen[-2000:])
    read()
stop = time.time() + pause
while time.time() < stop:
    read()
s.sendall(answer.encode() + b"\r")
stop = time.time() + 5
while time.time() < stop:
    read()
