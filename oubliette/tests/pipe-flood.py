#!/usr/bin/python3 -I
"""pipe-flood.py FD [SECONDS] — write to PID 1's pipe at /proc/1/fd/FD for a while.

Helper of oubliette/test-oubliette.sh (check "tamper: PID 1's timer pipe
written by the user does not fake a blocked copy"). PID 1 (the oubliette
start-up script) waits with a builtin read on a pipe nobody is meant to write
to; anyone in the session can open /proc/1/fd/<that fd> and write to it, which
makes the wait return at once. The start-up script's copy-append must bound its
wait by the clock, not by counting returns, so flooding that pipe cannot make
it give up on a copy that is simply taking a moment.

Opens the pipe for writing (a blocking write: when the pipe fills, this waits
until PID 1 reads, which is the point) and writes newlines until SECONDS (15 by
default) have passed.
"""
import os
import sys
import time

if len(sys.argv) < 2 or not sys.argv[1].isdigit():
    sys.exit("usage: pipe-flood.py FD [SECONDS]")
fd = int(sys.argv[1])
dur = float(sys.argv[2]) if len(sys.argv) > 2 else 15.0
try:
    w = os.open("/proc/1/fd/%d" % fd, os.O_WRONLY)
except OSError as e:
    sys.exit("cannot open /proc/1/fd/%d: %s" % (fd, e.strerror))
end = time.monotonic() + dur
while time.monotonic() < end:
    try:
        os.write(w, b"\n\n\n\n\n\n\n\n")
    except OSError:
        break
