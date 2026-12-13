#!/usr/bin/python3 -I
"""listeners.py ADDR:PORT [ADDR:PORT ...] — TCP listeners against an allow-list.

Helper of oubliette/test-oubliette.sh, fed to
`docker exec -i ... /usr/bin/python3 -I -` in a running session. The host
cannot see ports that are not published, and the image has no ss, nc or curl
to rely on, so the listeners are read from /proc/net/tcp and /proc/net/tcp6 in
the container's own network namespace. Each one is printed with the process
that holds the socket (found through /proc/<pid>/fd):

    ok       0.0.0.0:6901  pid 58 Xvnc: /usr/bin/Xvnc :1 ...
    EXTRA    0.0.0.0:4902  pid 100 kasm_audio_inpu: /dockerstartup/audio_input/...
    MISSING  127.0.0.1:11434

Exit status 1 when a listener is not on the list or a listed one is absent.
"""
import os
import socket
import struct
import sys

allowed = set(sys.argv[1:])


def address(hexaddr):
    """The kernel prints each 32-bit word of the address in host byte order."""
    words = [struct.pack("<I", int(hexaddr[i:i + 8], 16)) for i in range(0, len(hexaddr), 8)]
    raw = b"".join(words)
    if len(raw) == 4:
        return socket.inet_ntoa(raw)
    return "[%s]" % socket.inet_ntop(socket.AF_INET6, raw)


def listeners():
    found = {}
    for table in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(table) as f:
                rows = f.read().splitlines()[1:]
        except OSError:
            continue
        for row in rows:
            col = row.split()
            if len(col) < 10 or col[3] != "0A":      # 0A = TCP_LISTEN
                continue
            addr, port = col[1].rsplit(":", 1)
            found["%s:%d" % (address(addr), int(port, 16))] = col[9]   # -> socket inode
    return found


def owners():
    """socket inode -> "pid <pid> <comm>: <command line>" for every readable process."""
    held = {}
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            fds = os.listdir("/proc/%s/fd" % pid)
        except OSError:
            continue
        for fd in fds:
            try:
                link = os.readlink("/proc/%s/fd/%s" % (pid, fd))
            except OSError:
                continue
            if not link.startswith("socket:[") or link[8:-1] in held:
                continue
            try:
                with open("/proc/%s/comm" % pid) as f:
                    comm = f.read().strip()
                with open("/proc/%s/cmdline" % pid, "rb") as f:
                    cmd = f.read().replace(b"\0", b" ").decode("utf-8", "replace").strip()
            except OSError:
                comm, cmd = "?", "?"
            held[link[8:-1]] = "pid %s %s: %s" % (pid, comm, cmd[:160])
    return held


found = listeners()
held = owners()
bad = 0
for where in sorted(found):
    state = "ok" if where in allowed else "EXTRA"
    bad += state != "ok"
    print("%-8s %s  %s" % (state, where, held.get(found[where], "owner not visible (inode %s)" % found[where])))
for where in sorted(allowed - set(found)):
    bad += 1
    print("%-8s %s" % ("MISSING", where))
sys.exit(1 if bad else 0)
