# SPDX-License-Identifier: MPL-2.0
"""BUG-002: plays a file in bare libmpv (no app, no network) N times and
reports how long the clock (time-pos) stood still.

Usage (in the e2e runner image, PulseAudio started):
    python3 -I mpv_clock_probe.py FILE RUNS [mpv-option=value ...]

A worst hold near 2 s with ao=pulse and ~0 with ao=null means the audio
output, not the source, holds the clock."""
import ctypes, sys, time
lib = ctypes.CDLL("libmpv.so.2")
lib.mpv_create.restype = ctypes.c_void_p
lib.mpv_get_property_string.restype = ctypes.c_void_p
lib.mpv_get_property_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
lib.mpv_set_option_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
lib.mpv_initialize.argtypes = [ctypes.c_void_p]
lib.mpv_command_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
lib.mpv_terminate_destroy.argtypes = [ctypes.c_void_p]
lib.mpv_free.argtypes = [ctypes.c_void_p]
path = sys.argv[1]; runs = int(sys.argv[2]); opts = sys.argv[3:]
def tp(h):
    p = lib.mpv_get_property_string(h, b"time-pos")
    if not p: return None
    v = ctypes.cast(p, ctypes.c_char_p).value; lib.mpv_free(p); return float(v)
for r in range(runs):
    h = lib.mpv_create()
    lib.mpv_set_option_string(h, b"vo", b"null")
    lib.mpv_set_option_string(h, b"video-sync", b"audio")
    for o in opts:
        k, v = o.split("=", 1); lib.mpv_set_option_string(h, k.encode(), v.encode())
    lib.mpv_initialize(h)
    t0 = time.time(); lib.mpv_command_string(h, ("loadfile '%s'" % path).encode())
    last = None; lastmove = None; worst = 0; first = None
    while time.time() - t0 < 6:
        time.sleep(0.02); v = tp(h); now = time.time()
        if v is None: continue
        if first is None: first = now - t0
        if v != last: 
            if lastmove: worst = max(worst, now - lastmove)
            last = v; lastmove = now
    print("run %d opts=%s first_pos=%.2fs end_pos=%.2f worst_hold=%.2fs" % (r, opts, first or -1, last or -1, worst), flush=True)
    lib.mpv_terminate_destroy(h)
