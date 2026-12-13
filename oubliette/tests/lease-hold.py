#!/usr/bin/python3 -I
"""lease-hold.py PATH [PATH...] — take a write lease on each file and hold it.

Helper of oubliette/test-oubliette.sh (check "tamper: a lease on a file in
PID 1's way does not hold it"). A write lease (fcntl F_SETLEASE, F_WRLCK) on a
file makes another process's open of it for writing wait until the lease is
released or the kernel breaks it after /proc/sys/fs/lease-break-time seconds.
The session user owns the files under its spool and working directory and can
take such a lease. The test uses this to show that PID 1 (the oubliette
start-up script) no longer opens any of those files in its watch loop, so a
lease cannot freeze it.

Each PATH must be a file the caller owns. It is opened read-only; the lease is
then placed on that descriptor. F_SETLEASE fails with EAGAIN while any other
descriptor on the file is open, so it is retried for a few seconds (the audit
forwarder opens the copy only in short bursts). SIGIO, raised when the lease is
broken, is ignored. Once every lease is held the script prints "leases held: N"
and sleeps, so the caller can tell the leases are in place before it acts.
"""
import fcntl
import os
import signal
import sys
import time

signal.signal(signal.SIGIO, signal.SIG_IGN)
held = []
for path in sys.argv[1:]:
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError as e:
        print("cannot open %s: %s" % (path, e.strerror), file=sys.stderr)
        sys.exit(1)
    deadline = time.monotonic() + 15
    while True:
        try:
            fcntl.fcntl(fd, fcntl.F_SETLEASE, fcntl.F_WRLCK)
            held.append(fd)
            break
        except OSError as e:
            if time.monotonic() >= deadline:
                print("could not take a write lease on %s: %s" % (path, e.strerror), file=sys.stderr)
                sys.exit(1)
            time.sleep(0.2)
print("leases held: %d" % len(held))
sys.stdout.flush()
time.sleep(120)
