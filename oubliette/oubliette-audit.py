#!/usr/bin/python3 -I
"""oubliette-audit: the KASM Ubuntu Oubliette audit forwarder.

Started by /dockerstartup/vnc_startup.sh (PID 1) after Xvnc is up. One
long-lived process that never starts another program: every command it ran
would itself be recorded and fed back in.

It follows four files and turns what it finds into lines on the container log

    MESA_AUDIT v1 {"t":...,"seq":...,"user":...,"exec_id":...,"src":...,"ev":...}

next to the MESA_METRICS beacon lines, and appends the same lines to a file on
the working-directory volume, which outlives a container restart.

  <spool>/exec.log    snoopy (/etc/ld.so.preload): programs started through
                      libc execve/execv           -> src "exec",  ev "cmd"
  <spool>/bash.log    /etc/oubliette/bash-audit.sh and bashrc-audit.sh:
                      `bash -c` strings, scripts, interactive lines
                                                  -> src "bash",  ev "cmd"
  <spool>/events.log  agent hooks, one JSON object per line
                                                  -> src "claude"|"codex"|"opencode", ev "tool"
  the Xvnc log        viewer connections, requests to /api/ and 4xx answers
                                                  -> src "xvnc"
plus a /proc sweep for processes none of the above reported (src "proc").

Any KasmVNC "DLP: ... clipboard bytes" line means a clipboard transfer went
through although the policy disables it: the forwarder reports policy_violation
and signals PID 1 (SIGUSR1), which ends the session. A paste into the session
that Xvnc refuses is logged by it and reported as clipboard_refused; a blocked
copy out of the session leaves no line, so none is reported.

Limits, by construction: the session user owns this process and the spool, so
the record is evidence, not proof. Command lines can contain PHI. Commands in
the first STARTUP_QUIET seconds (the desktop starting) are counted, not listed.
"""
import argparse
import errno
import hashlib
import json
import os
import re
import signal
import stat
import sys
import time

STARTUP_QUIET = 15        # s: desktop start-up commands are summarised
SWEEP_EVERY = 5           # s between /proc sweeps
HEARTBEAT_EVERY = 2       # s; PID 1 ends the session if this stops changing
STATE_EVERY = 600         # s between session_state records
BUCKET_SIZE = 300         # command records allowed in a burst ...
BUCKET_RATE = 0.5         # ... refilled per second (300 per 10 minutes)
MAX_CMD = 1500            # characters of a command line kept
MAX_LINE = 3900           # bytes per emitted line: one atomic pipe write
POLL = 0.5
READ_BUDGET = 8 << 20     # bytes taken from one file per cycle
SPILL_MAX = 200 << 20     # bytes of rate-limited records the copy takes; then the log again
SPILL_BATCH = 256           # rate-limited records held in memory before commit and write

# The three open-ended fields that follow (exe, cwd, cmd) are split by hand in
# on_exec(): as one pattern they take quadratic time on a crafted line, and the
# session user can write to the spool.
EXEC_HEAD = re.compile(r"OUB1 (\d+\.\d+) pid=(\d+) ppid=(\d+) sid=(\d+) tty=(\S*) exe=")
XVNC_LINE = 4096          # characters of an Xvnc log line that are looked at
BASH_RE = re.compile(r"^OUB2 (\d+(?:\.\d+)?) kind=([ci]) pid=(\d+) ppid=(\d+) cmd=(.*)$", re.S)
CONN_RE = re.compile(r"\[PRIO\] Connections: (accepted|closed): (\S+)(?: \((.*)\))?\s*$")
DLP_RE = re.compile(r"DLP: (.*)$")
# a completed clipboard transfer, as Xvnc 1.3.4 words it:
#   DLP: client <peer>: sent|received <n> (<m> requested) clipboard bytes, id <i>
#   DLP: client <peer>: sent|received <n> clipboard mimes, id <i>
CLIP_RE = re.compile(r"DLP: client \S+: (\w+) (\d+) (?:\(\d+ requested\) )?clipboard (bytes|mimes)")
HTTP_RE = re.compile(r'websocket \d+: \S+ \S+ \S+ "(GET|POST|PUT|DELETE|HEAD) (\S+) HTTP/[\d.]+" (\d{3}) ')

EVENT_KEYS = ("t", "src", "ev", "phase", "tool", "id", "path", "cmd", "status")
EVENT_SRCS = ("claude", "codex", "opencode")


def proc_start(pid):
    """Start time of a process in clock ticks since boot, as text; "" if it is gone."""
    try:
        with open("/proc/%d/stat" % pid, "rb") as f:
            stat = f.read().decode("utf-8", "replace")
        return stat[stat.rindex(")") + 2:].split()[19]
    except (OSError, ValueError, IndexError):
        return ""


def clip(s, budget):
    """Shorten s so that its JSON form is at most about `budget` bytes."""
    if len(json.dumps(s)) <= budget + 2:
        return s
    keep = budget
    while keep > 0 and len(json.dumps(s[:keep])) > budget:
        keep = keep * 3 // 4
    return s[:keep] + "...[cut]"


class Follower:
    """Follow a file by name, yielding complete lines. Reports truncation or
    replacement, which nothing in the image does to these files."""

    def __init__(self, path):
        self.path = path
        self.fd = None
        self.ino = None
        self.pos = 0
        self.buf = b""

    def read(self):
        tamper = None
        try:
            st = os.stat(self.path)
        except OSError:
            if self.fd is not None:
                tamper = "removed"
                self._close()
            return [], tamper
        if self.fd is not None and (st.st_ino != self.ino or st.st_size < self.pos):
            tamper = "replaced" if st.st_ino != self.ino else "truncated"
            self._close()
        if self.fd is None:
            try:
                self.fd = os.open(self.path, os.O_RDONLY | os.O_NONBLOCK)
            except OSError:
                return [], tamper
            self.ino = os.fstat(self.fd).st_ino
            self.pos = 0
            self.buf = b""
        lines = []
        chunks = [self.buf]
        got = 0
        while got < READ_BUDGET:            # the rest waits for the next cycle,
            try:                            # so the heartbeat keeps its pace
                chunk = os.read(self.fd, 65536)
            except OSError:
                break
            if not chunk:
                break
            got += len(chunk)
            chunks.append(chunk)
        self.pos += got
        self.buf = b"".join(chunks)
        if b"\n" in self.buf:
            parts = self.buf.split(b"\n")
            self.buf = parts.pop()
            lines = [p.decode("utf-8", "replace") for p in parts]
        if len(self.buf) > 65536:           # a line with no end: do not hold it for ever
            lines.append(self.buf.decode("utf-8", "replace"))
            self.buf = b""
        return lines, tamper

    def _close(self):
        try:
            os.close(self.fd)
        except OSError:
            pass
        self.fd = None


class Forwarder:
    def __init__(self, a):
        self.a = a
        self.seq = 0
        self.start = time.monotonic()
        self.tokens = float(BUCKET_SIZE)
        self.refilled = self.start
        self.suppressed = {}
        self.suppressed_since = None
        self.startup = 0
        self.startup_done = False
        self.counts = {"cmd": 0, "tool": 0, "conn": 0, "suppressed": 0, "unrecorded": 0}
        self.last = None            # last command record, for collapsing repeats
        self.seen = {}              # pid -> last time snoopy/bash reported it
        self.procs = {}             # pid -> starttime, from the sweep
        self.swept = False
        self.copy_fd = None
        self.copy_retry = 0.0
        self.spilled = 0            # rate-limited records written to the copy, this summary
        self.on_log = 0             # ... that went to the container log after all
        self.unrecorded = 0         # ... that could not be written anywhere
        self.spill_bytes = 0
        # A rate-limited record is normally kept in the copy only, and the
        # session user can edit that file. So the container log, which they can
        # add to but not take from, is told first: a running count and SHA-256
        # over all rate-limited records, written BEFORE the records themselves
        # (flush_spill). verify-audit.py recomputes it.
        self.pending = []           # rate-limited records built, not yet committed
        self.spill_n = 0            # rate-limited records committed since this start
        self.spill_hash = hashlib.sha256()
        self.copy_id = None         # (st_dev, st_ino) of the open copy
        self.copy_size = 0          # the size it must have at least
        self.copy_checking = False
        self.copy_odd = 0           # 1: the path is not a plain file, to report; 2: reported
        self.beacon_sid = a.drop_sid if a.drop_sid and a.drop_start else 0
        self.followers = {
            "exec": Follower(os.path.join(a.spool, "exec.log")),
            "bash": Follower(os.path.join(a.spool, "bash.log")),
            "events": Follower(os.path.join(a.spool, "events.log")),
            "xvnc": Follower(a.xvnc_log),
        }
        self.pending_exec = None
        self.pending_size = 0
        self.hb = 0
        self.next_hb = 0.0
        self.hb_bad = False
        self.hb_fd = None
        n = getattr(a, "heartbeat_fd", -1)
        if n is not None and n >= 0:
            # PID 1's pipe. Opened again so that O_NONBLOCK is ours alone: a pipe
            # someone filled must not hold the forwarder.
            try:
                self.hb_fd = os.open("/proc/self/fd/%d" % n, os.O_WRONLY | os.O_NONBLOCK | os.O_CLOEXEC)
            except OSError:
                self.hb_fd = None   # no heartbeat reaches PID 1: it ends the session

    # ---- output -------------------------------------------------------------
    def emit(self, src, ev, **fields):
        self.flush_spill()              # nothing overtakes a held record
        data = self.build(src, ev, fields)
        try:
            os.write(1, data)
        except OSError:
            pass
        self._copy(data)

    def build(self, src, ev, fields):
        self.seq += 1
        rec = {"t": round(time.time(), 3), "seq": self.seq, "user": self.a.user,
               "exec_id": self.a.exec_id, "src": src, "ev": ev}
        rec.update({k: v for k, v in fields.items() if v not in (None, "")})
        line = "MESA_AUDIT v1 " + json.dumps(rec, separators=(",", ":"))
        if len(line) > MAX_LINE:
            # Shorten, never slice the serialised text: a line must stay one JSON
            # object. json.dumps writes non-ASCII as \uXXXX (6 bytes a character),
            # so the budget is counted on the encoded form.
            rec["cut"] = True
            for budget in (400, 120, 30):
                for key, val in rec.items():
                    if key in ("user", "exec_id", "src", "ev"):
                        continue
                    if isinstance(val, str):
                        rec[key] = clip(val, budget)
                    elif isinstance(val, list):
                        rec[key] = [{k: clip(v, budget // 4) if isinstance(v, str) else v for k, v in i.items()}
                                    if isinstance(i, dict) else i for i in val]
                line = "MESA_AUDIT v1 " + json.dumps(rec, separators=(",", ":"))
                if len(line) <= MAX_LINE:
                    break
            else:
                rec = {k: rec[k] for k in ("t", "seq", "user", "exec_id", "src", "ev", "cut")}
                line = "MESA_AUDIT v1 " + json.dumps(rec, separators=(",", ":"))
        return (line + "\n").encode()

    def _copy(self, data):
        """Append to the working-directory copy; returns how many bytes of data went in."""
        if not self.a.copy or time.monotonic() < self.copy_retry:
            return 0
        done = 0
        try:
            if self.copy_fd is None:
                # The session user owns this directory. O_NONBLOCK and the type
                # check keep a FIFO put in the copy's place from stalling the
                # forwarder; O_NOFOLLOW keeps it from writing through a link.
                fd = os.open(self.a.copy, os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NONBLOCK
                             | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
                st = os.fstat(fd)
                if not stat.S_ISREG(st.st_mode):
                    os.close(fd)
                    raise OSError(errno.ELOOP, "not a regular file")
                self.copy_fd, self.copy_odd = fd, 0
                self.copy_id, self.copy_size = (st.st_dev, st.st_ino), st.st_size
                # a line cut short by an earlier failed write must not swallow this one
                if st.st_size and os.pread(fd, 1, st.st_size - 1) != b"\n":
                    self.copy_size += os.write(fd, b"\n")
            view = memoryview(data)
            while done < len(data):
                n = os.write(self.copy_fd, view[done:])
                if n <= 0:
                    raise OSError(errno.EIO, "short write")
                done += n
                self.copy_size += n
        except OSError as e:
            # A full or read-only working directory, or something that is not a
            # file: leave the copy alone for a while. Ordinary records are on
            # the container log already, and rate-limited ones fall back to it
            # (flush_spill).
            if e.errno in (errno.ELOOP, errno.EISDIR, errno.ENXIO, errno.ENOTDIR,
                           errno.ENAMETOOLONG) and not self.copy_odd:
                self.copy_odd = 1
            if self.copy_fd is not None:
                try:
                    os.close(self.copy_fd)
                except OSError:
                    pass
            self.copy_fd = None
            self.copy_retry = time.monotonic() + 30
        return done

    def check_copy(self):
        """Report a copy that was removed, replaced or cut short, and start a new one.

        Once per cycle. An edit that keeps the file's size is not seen here;
        the checkpoints on the container log are what shows it afterwards."""
        if self.copy_checking:
            return
        if self.copy_odd == 1:
            self.copy_odd = 2
            self.copy_checking = True
            try:
                self.emit("audit", "tamper", detail="audit copy is not a regular file")
            finally:
                self.copy_checking = False
        if self.copy_fd is None:
            return
        why = None
        try:
            st = os.fstat(self.copy_fd)
            if st.st_nlink == 0:
                why = "removed"
            elif st.st_size < self.copy_size:
                why = "truncated"
            else:
                now = os.stat(self.a.copy)
                if (now.st_dev, now.st_ino) != self.copy_id:
                    why = "replaced"
        except OSError:
            why = "removed"
        if not why:
            return
        try:
            os.close(self.copy_fd)
        except OSError:
            pass
        self.copy_fd = None
        self.copy_checking = True
        try:
            self.emit("audit", "tamper", detail="audit copy %s" % why)
        finally:
            self.copy_checking = False

    def flush_spill(self):
        """Commit the held rate-limited records, then write them.

        The checkpoint ("spill": how many such records since this forwarder
        started, and the SHA-256 over exactly those lines, in order) goes on
        the container log BEFORE the records go anywhere. Whatever happens to
        the copy afterwards, the log already says how many there are and what
        they hash to. A forwarder killed in between leaves a checkpoint without
        its records, which verify-audit.py reports; it cannot leave records in
        the copy that no checkpoint covers.

        Then the records: to the copy only, which keeps a burst off the
        container log. When the copy cannot take them (not writable, or
        spill_max bytes of such records are in it already) the container log
        gets them after all: a burst cannot be used to run a command
        unrecorded, at the price of a noisy log in exactly those two cases."""
        if not self.pending:
            return
        batch, self.pending = self.pending, []
        for data in batch:
            self.spill_hash.update(data)
        self.spill_n += len(batch)
        mark = self.build("audit", "spill", {"n": self.spill_n, "sha256": self.spill_hash.hexdigest()})
        try:
            os.write(1, mark)
        except OSError:
            pass
        done = 0
        if self.spill_bytes < self.a.spill_max:
            wrote = self._copy(b"".join(batch))
            for data in batch:                  # whole records only
                if wrote < len(data):
                    break
                wrote -= len(data)
                done += 1
                self.spill_bytes += len(data)
        self.spilled += done
        for data in batch[done:]:
            try:
                os.write(1, data)
                self.on_log += 1
            except OSError:
                self.unrecorded += 1
                self.counts["unrecorded"] += 1
        if done:
            self._copy(mark)                    # the copy shows the checkpoints too

    # ---- the beacon's session ------------------------------------------------
    def beacon(self):
        """True while the metrics beacon PID 1 started is still that process.

        Its commands are dropped by session id. A session id is a PID, and a
        PID is reused once the session is gone, so the id alone would let a
        later session of the user's own inherit the exemption."""
        if not self.beacon_sid:
            return False
        if proc_start(self.beacon_sid) == self.a.drop_start:
            return True
        self.beacon_sid = 0
        self.emit("audit", "beacon_gone", detail="the metrics beacon is no longer running; "
                  "its session is no longer left out of the command record")
        return False

    # ---- command records: start-up summary, repeats, rate limit -------------
    def command(self, src, pid, cmd, **fields):
        now = time.monotonic()
        if not self.startup_done:
            self.startup += 1
            return
        cmd = cmd[:MAX_CMD]
        # the same command line and program, from the same directory
        key = (src, cmd, fields.get("exe"), fields.get("cwd"))
        if self.last and self.last[0] == key and now - self.last[1] < 2:
            self.last[2] += 1
            return
        self.flush_repeat()
        self.tokens = min(BUCKET_SIZE, self.tokens + (now - self.refilled) * BUCKET_RATE)
        self.refilled = now
        if self.tokens < 1:
            # Over the limit: never dropped. The record is held for a moment
            # and written by flush_spill(), after its checkpoint.
            name = fields.get("exe") or cmd.split(" ", 1)[0]
            self.suppressed[name] = self.suppressed.get(name, 0) + 1
            self.counts["suppressed"] += 1
            if self.suppressed_since is None:
                self.suppressed_since = now
            self.pending.append(self.build(src, "cmd", dict(fields, pid=pid, cmd=cmd, limited=True)))
            if len(self.pending) >= SPILL_BATCH:
                self.flush_spill()
            return
        self.tokens -= 1
        self.counts["cmd"] += 1
        self.emit(src, "cmd", pid=pid, cmd=cmd, **fields)
        self.last = [key, now, 0]

    def flush_repeat(self):
        if self.last and self.last[2]:
            self.emit(self.last[0][0], "cmd_repeat", cmd=self.last[0][1], n=self.last[2])
        self.last = None

    def flush_suppressed(self, force=False):
        if not self.suppressed:
            return
        self.flush_spill()              # so the counts below are final
        now = time.monotonic()
        if not force and now - self.suppressed_since < 60:
            return
        top = sorted(self.suppressed.items(), key=lambda kv: -kv[1])[:8]
        self.emit("audit", "suppressed", n=sum(self.suppressed.values()), distinct=len(self.suppressed),
                  in_copy=self.spilled, on_log=self.on_log, unrecorded=self.unrecorded,
                  top=[{"exe": clip(k, 300), "n": v} for k, v in top])
        self.suppressed = {}
        self.suppressed_since = None
        self.spilled = self.on_log = self.unrecorded = 0

    # ---- inputs ----------------------------------------------------------------
    def on_exec(self, line):
        m = EXEC_HEAD.match(line)
        if not m:
            return
        exe, sep1, rest = line[m.end():].partition(" cwd=")
        cwd, sep2, cmd = rest.partition(" cmd=")
        if not sep1 or not sep2:
            return
        _, pid, ppid, sid, tty = m.groups()
        pid, sid = int(pid), int(sid)
        self.seen[pid] = time.monotonic()
        if sid and sid == self.beacon_sid and self.beacon():
            return                      # the metrics beacon's own date/awk/sleep
        self.command("exec", pid, cmd.replace("\n", "\\n"), ppid=int(ppid), exe=exe, cwd=cwd,
                     tty=None if tty == "(none)" else tty)

    def exec_lines(self, lines):
        # snoopy does not escape newlines inside an argument: a line that does
        # not start a record continues the previous one
        for i, line in enumerate(lines):
            if not i & 255:
                self.beat()
            if line.startswith("OUB1 "):
                if self.pending_exec is not None:
                    self.on_exec("\n".join(self.pending_exec))
                self.pending_exec = [line]
                self.pending_size = len(line)
            elif self.pending_exec is not None and self.pending_size < 65536:
                # (a command line is cut at MAX_CMD anyway: no need to keep more)
                self.pending_exec.append(line)
                self.pending_size += len(line) + 1
        if self.pending_exec is not None:
            self.on_exec("\n".join(self.pending_exec))
            self.pending_exec = None

    def on_bash(self, line):
        m = BASH_RE.match(line)
        if not m:
            return
        _, kind, pid, ppid, cmd = m.groups()
        pid = int(pid)
        self.seen[pid] = time.monotonic()
        self.command("bash", pid, cmd, ppid=int(ppid), kind="line" if kind == "i" else "exec")

    def on_event(self, line):
        try:
            rec = json.loads(line)
        except ValueError:
            self.emit("audit", "bad_event", detail=line[:200])
            return
        if not isinstance(rec, dict) or rec.get("src") not in EVENT_SRCS:
            self.emit("audit", "bad_event", detail=line[:200])
            return
        fields = {}
        for k in EVENT_KEYS:
            v = rec.get(k)
            if k in ("t", "src", "ev") or v in (None, ""):
                continue
            fields[k] = str(v).replace("\n", " ")[:MAX_CMD if k == "cmd" else 400]
        self.counts["tool"] += 1
        self.emit(rec["src"], "tool", **fields)

    def on_xvnc(self, line):
        line = line[:XVNC_LINE]         # Xvnc's own lines are short; the log is the user's
        m = CONN_RE.search(line)
        if m:
            self.counts["conn"] += 1
            self.emit("xvnc", "viewer_" + ("connected" if m.group(1) == "accepted" else "disconnected"),
                      peer=m.group(2), reason=m.group(3))
            return
        m = DLP_RE.search(line)
        if m:
            clip_m = CLIP_RE.search(line)
            if clip_m and int(clip_m.group(2)) > 0:
                self.emit("xvnc", "policy_violation", detail="clipboard transfer although disabled",
                          direction=clip_m.group(1), n=int(clip_m.group(2)), unit=clip_m.group(3))
                try:
                    os.kill(1, signal.SIGUSR1)      # PID 1 ends the session
                except OSError:
                    pass
            elif "refused to" in line and "clipboard" in line:
                # a paste into the session hit the 1-byte limit. A copy out of
                # the session leaves no line at all.
                self.emit("xvnc", "clipboard_refused", detail=m.group(1)[:300])
            else:
                self.emit("xvnc", "dlp", detail=m.group(1)[:300])
            return
        m = HTTP_RE.search(line)
        if m:
            method, path, status = m.group(1), m.group(2), int(m.group(3))
            if path.startswith("/api/") or 400 <= status < 500:
                self.emit("xvnc", "http", method=method, path=path[:300], status=status)

    # ---- /proc sweep -------------------------------------------------------------
    def sweep(self):
        now = time.monotonic()
        current = {}
        me = os.getpid()
        try:
            pids = [int(d) for d in os.listdir("/proc") if d.isdigit()]
        except OSError:
            return
        for pid in pids:
            if pid in (1, me):
                continue
            try:
                with open("/proc/%d/stat" % pid, "rb") as f:
                    stat = f.read().decode("utf-8", "replace")
                rest = stat[stat.rindex(")") + 2:].split()
                ppid, sid, start = int(rest[1]), int(rest[3]), rest[19]
            except (OSError, ValueError, IndexError):
                continue
            current[pid] = start
            if self.procs.get(pid) == start:
                continue
            if not self.swept or (sid and sid == self.beacon_sid and self.beacon()):
                continue                # first pass is the baseline; beacon children
            if now - self.seen.get(pid, -1e9) < 60:
                continue                # already reported by snoopy or the bash layer
            try:
                with open("/proc/%d/cmdline" % pid, "rb") as f:
                    cmd = f.read().replace(b"\0", b" ").decode("utf-8", "replace").strip()
                exe = os.readlink("/proc/%d/exe" % pid)
            except OSError:
                continue
            if not cmd:
                continue
            try:                        # a fork that has not exec'd is its parent again
                with open("/proc/%d/cmdline" % ppid, "rb") as f:
                    if f.read().replace(b"\0", b" ").decode("utf-8", "replace").strip() == cmd:
                        continue
            except OSError:
                pass
            self.command("proc", pid, cmd.replace("\n", "\\n"), ppid=ppid, exe=exe)
        self.procs = current
        self.swept = True
        for pid in [p for p, t in self.seen.items() if now - t > 300]:
            del self.seen[pid]

    # ---- heartbeat ------------------------------------------------------------------
    def beat(self):
        """The heartbeat for PID 1, when one is due. Also called from inside the
        line loops: a forwarder working through a backlog has not stalled."""
        now = time.monotonic()
        if now < self.next_hb:
            return
        self.next_hb = now + HEARTBEAT_EVERY
        self.beacon()                   # notices a dead beacon within a heartbeat
        self.hb += 1
        if self.hb_fd is not None:
            try:
                os.write(self.hb_fd, b".")
            except OSError:
                pass                    # a full pipe: PID 1 has plenty to read
            return
        # Run by hand without --heartbeat-fd (the tests do): a file in the spool.
        try:
            fd = os.open(os.path.join(self.a.spool, "heartbeat"),
                         os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NONBLOCK | os.O_NOFOLLOW, 0o600)
            try:
                if not stat.S_ISREG(os.fstat(fd).st_mode):
                    raise OSError(errno.ELOOP, "not a regular file")
                os.write(fd, b"%d\n" % self.hb)
            finally:
                os.close(fd)
            self.hb_bad = False
        except OSError:
            if not self.hb_bad:
                self.hb_bad = True
                self.emit("audit", "tamper", detail="heartbeat cannot be written")

    # ---- main loop ------------------------------------------------------------------
    def run(self):
        next_sweep = 0.0
        next_state = time.monotonic() + STATE_EVERY
        self.emit("audit", "forwarder_start", pid=os.getpid())
        while True:
            now = time.monotonic()
            if not self.startup_done and now - self.start >= STARTUP_QUIET:
                self.startup_done = True
                self.emit("audit", "startup_summary", commands=self.startup, quiet_s=STARTUP_QUIET)
            for name, handler in (("exec", self.exec_lines), ("bash", None),
                                  ("events", None), ("xvnc", None)):
                lines, tamper = self.followers[name].read()
                if tamper:
                    self.emit("audit", "tamper", detail="%s log %s" % (name, tamper))
                if name == "exec":
                    handler(lines)
                    continue
                for i, line in enumerate(lines):
                    if not i & 255:
                        self.beat()
                    if not line:
                        continue
                    if name == "bash":
                        self.on_bash(line)
                    elif name == "events":
                        self.on_event(line)
                    else:
                        self.on_xvnc(line)
            self.flush_spill()
            self.check_copy()
            if now >= next_sweep:
                self.sweep()
                next_sweep = now + SWEEP_EVERY
            if self.last and now - self.last[1] >= 2:
                self.flush_repeat()
            self.flush_suppressed()
            self.beat()
            if now >= next_state:
                self.flush_suppressed(force=True)
                self.emit("audit", "session_state", uptime_s=int(now - self.start), **self.counts)
                next_state = now + STATE_EVERY
            self.flush_spill()              # also what the sweep just added
            time.sleep(POLL)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--user", required=True)
    p.add_argument("--exec-id", required=True)
    p.add_argument("--spool", default="/var/log/oubliette")
    p.add_argument("--xvnc-log", required=True)
    p.add_argument("--copy", default="")
    p.add_argument("--drop-sid", type=int, default=0,
                   help="session id of the metrics beacon: its commands are not recorded")
    p.add_argument("--drop-start", default="",
                   help="start time of that process (field 22 of /proc/<pid>/stat); "
                        "without it nothing is left out")
    p.add_argument("--heartbeat-fd", type=int, default=-1,
                   help="an inherited pipe to write the heartbeat to (PID 1 passes one); "
                        "without it the heartbeat is the file <spool>/heartbeat")
    p.add_argument("--spill-max", type=int, default=SPILL_MAX,
                   help="bytes of rate-limited records written to the copy only; past that "
                        "they go to the container log (the tests set it low)")
    fwd = Forwarder(p.parse_args())
    while True:
        try:
            fwd.run()
        except Exception as e:                      # never die on bad input
            try:
                fwd.emit("audit", "forwarder_error", detail=repr(e)[:300])
            except Exception:
                pass
            time.sleep(1)


if __name__ == "__main__":
    sys.exit(main())
