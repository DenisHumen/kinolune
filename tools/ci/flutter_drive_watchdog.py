#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Run `flutter drive` with a connection watchdog and retries (BUG-039).

On the macOS runners `flutter drive` sometimes hangs after the Xcode build:
the app never connects and no `VMServiceFlutterDriver: Connecting` line
appears. Waiting for the job timeout costs 20+ minutes per hang. This wrapper
watches the output and, when the driver has not connected within
--connect-timeout seconds after the build finished, kills the whole process
group, runs --on-retry (for example, rebooting the simulator) and tries
again, up to --tries times.

Only a missing connection (or a known launch error before the connection) is
retried. Once the driver has connected, the run belongs to the test: a
failing test, or a test still running after --run-timeout, fails at once.

Usage:
  flutter_drive_watchdog.py [--tries 3] [--connect-timeout 210]
      [--build-timeout 900] [--run-timeout 900] [--on-retry CMD] -- flutter drive ...

Exit status: 0 on success; the command's own status when it failed after
connecting or with an error that is not retried; 1 when every try hung.
"""

from __future__ import annotations

import argparse
import os
import re
import signal
import subprocess
import sys
import threading
import time

# The build is over (iOS simulator / macOS); the connection timer starts here.
BUILT = re.compile(r"Xcode build done|Built build/")
# The driver started to talk to the app: from here on failures are real.
CONNECTED = re.compile(r"VMServiceFlutterDriver: Connecting")
# Launch errors before the connection that are the same flake, not a test result.
LAUNCH_FLAKE = re.compile(
    r"Error waiting for a debug connection"
    r"|The log reader stopped unexpectedly"
    r"|Unable to start the app on the device"
    r"|Error launching application"
)

HUNG = "hung"
PASSED = "passed"
FAILED = "failed"
FLAKE = "flake"


class Try:
    """One run of the command; collects what the output says about it."""

    def __init__(self) -> None:
        self.built_at: float | None = None
        self.connected = False
        self.launch_flake = False
        self.lock = threading.Lock()

    def feed(self, line: str) -> None:
        with self.lock:
            if self.built_at is None and BUILT.search(line):
                self.built_at = time.monotonic()
            if CONNECTED.search(line):
                self.connected = True
            if not self.connected and LAUNCH_FLAKE.search(line):
                self.launch_flake = True


def _pump(stream, state: Try, out) -> None:
    for raw in iter(stream.readline, b""):
        line = raw.decode("utf-8", errors="replace")
        out.write(line)
        out.flush()
        state.feed(line)
    stream.close()


def _kill_group(proc: subprocess.Popen, grace: float) -> None:
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(proc.pid, sig)
        except ProcessLookupError:
            return
        try:
            proc.wait(timeout=grace)
            return
        except subprocess.TimeoutExpired:
            continue


def run_once(cmd: list[str], args: argparse.Namespace, out=sys.stdout) -> tuple[str, int]:
    """Runs the command once. Returns (outcome, exit status)."""
    state = Try()
    started = time.monotonic()
    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        stdin=subprocess.DEVNULL,
        start_new_session=True,
    )
    reader = threading.Thread(target=_pump, args=(proc.stdout, state, out), daemon=True)
    reader.start()
    connected_at: float | None = None
    while True:
        rc = proc.poll()
        now = time.monotonic()
        with state.lock:
            built_at, connected = state.built_at, state.connected
        if connected and connected_at is None:
            connected_at = now
        if rc is not None:
            # The process group may keep children (the app, a log reader): end them too.
            _kill_group(proc, args.grace)
            reader.join(timeout=5)
            with state.lock:
                connected, flake = state.connected, state.launch_flake
            if rc == 0:
                return PASSED, 0
            if not connected and flake:
                return FLAKE, rc
            return FAILED, rc
        if connected_at is not None:
            if now - connected_at > args.run_timeout:
                _kill_group(proc, args.grace)
                reader.join(timeout=5)
                out.write(
                    f"::error::the test was still running {args.run_timeout:g}s after the driver connected\n"
                )
                return FAILED, 124
        elif built_at is not None:
            if now - built_at > args.connect_timeout:
                _kill_group(proc, args.grace)
                reader.join(timeout=5)
                return HUNG, 124
        elif now - started > args.build_timeout:
            _kill_group(proc, args.grace)
            reader.join(timeout=5)
            return HUNG, 124
        time.sleep(args.poll)


def main(argv: list[str] | None = None, out=sys.stdout) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--tries", type=int, default=3)
    parser.add_argument("--connect-timeout", type=float, default=210,
                        help="seconds from the end of the build to the driver connection")
    parser.add_argument("--build-timeout", type=float, default=900,
                        help="seconds from the start to the end of the build")
    parser.add_argument("--run-timeout", type=float, default=900,
                        help="seconds the test may run after the driver connected")
    parser.add_argument("--on-retry", default="", help="shell command run before each retry")
    parser.add_argument("--grace", type=float, default=10, help=argparse.SUPPRESS)
    parser.add_argument("--poll", type=float, default=1, help=argparse.SUPPRESS)
    parser.add_argument("cmd", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    cmd = args.cmd[1:] if args.cmd[:1] == ["--"] else args.cmd
    if not cmd:
        parser.error("no command after --")

    for attempt in range(1, args.tries + 1):
        outcome, rc = run_once(cmd, args, out)
        if outcome == PASSED:
            return 0
        if outcome == FAILED:
            out.write(f"::error::flutter drive failed with status {rc} (try {attempt})\n")
            return rc or 1
        why = (
            "never connected to the app (no VMServiceFlutterDriver: Connecting)"
            if outcome == HUNG
            else f"could not launch the app (status {rc})"
        )
        if attempt == args.tries:
            out.write(f"::error::flutter drive {why} in {args.tries} tries (BUG-039)\n")
            return 1
        out.write(f"::warning::flutter drive {why} (try {attempt}), retrying\n")
        out.flush()
        if args.on_retry:
            subprocess.run(args.on_retry, shell=True, check=False)
    return 1


if __name__ == "__main__":
    sys.exit(main())
