#!/usr/bin/python3 -I
"""check-commit.py DIR N VERIFY — a forwarder killed in the middle of a burst.

Helper of oubliette/test-oubliette.sh (check "static forwarder commits
rate-limited records before writing them"). The test ran the shipped forwarder
on a scratch spool under DIR, appended N distinct commands (`: oubk1` ...
`: oubkN`, far more than it can take in a second) to its bash.log, and killed
it with SIGKILL while it was writing them out. DIR/out is its stdout, which in
a session is the container log; DIR/copy.log its working-directory copy.
VERIFY is the repository's verify-audit.py.

A record over the rate limit goes to the copy, a file the session user can
edit, and the log only gets a `spill` checkpoint: a count and a SHA-256 over
those records. The checkpoint has to be on the log BEFORE the records it
covers are written. Then, wherever the forwarder dies, the log speaks of at
least as many records as exist, and taking some away shows. Required:

  * the kill came in mid-burst: fewer than N commands are recorded (else 77);
  * stdout has at least one `spill` checkpoint;
  * the records marked limited, in the copy and on stdout together, are not
    more than the last checkpoint's n;
  * with the last three limited records removed from the copy, verify-audit.py
    exits 1.

That the untouched pair verifies is NOT required: the forwarder may have died
between a checkpoint and the records it announces, and then verify-audit.py
rightly says that records are missing. Its exit status is reported.

Prints one line and exits 0; or what is wrong, and exits 1; 77 when the run
cannot show it.
"""
import json
import os
import subprocess
import sys

PREFIX = b"MESA_AUDIT v1 "

if len(sys.argv) != 4 or not sys.argv[2].isdigit():
    sys.exit("usage: check-commit.py DIR N VERIFY")
top, count, verify = sys.argv[1], int(sys.argv[2]), sys.argv[3]
out_path, copy_path = os.path.join(top, "out"), os.path.join(top, "copy.log")


def load(path):
    """([(raw line, record or None)], lines that are not a record) of a file."""
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except OSError as err:
        print("cannot read %s: %s" % (path, err.strerror))
        sys.exit(1)
    lines, bad = [], 0
    for line in raw.split(b"\n"):
        if not line:
            continue
        rec = None
        if line.startswith(PREFIX):
            try:
                rec = json.loads(line[len(PREFIX):].decode("utf-8"))
            except ValueError:
                rec = None
        if not isinstance(rec, dict):
            rec, bad = None, bad + 1
        lines.append((line, rec))
    return lines, bad


def run_verify(copy):
    p = subprocess.run([sys.executable, "-I", verify, "--log", out_path, "--copy", copy],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return p.returncode, p.stdout.decode("utf-8", "replace")


out, out_bad = load(out_path)
copy, copy_bad = load(copy_path)
# a line cut short by the kill can only be the last one of a file
if out_bad > 1 or copy_bad > 1:
    print("%d lines on stdout and %d in the copy are not MESA_AUDIT JSON objects" % (out_bad, copy_bad))
    sys.exit(1)

ours = set()
for _, rec in out + copy:
    if rec and rec.get("ev") == "cmd" and str(rec.get("cmd", "")).startswith(": oubk"):
        ours.add(rec["cmd"])
if not ours:
    print("none of the %d commands is recorded: the forwarder was killed before it read them" % count)
    sys.exit(77)
if len(ours) >= count:
    print("all %d commands were recorded before the kill: it did not come in mid-burst" % count)
    sys.exit(77)

lim_out = sum(1 for _, rec in out if rec and rec.get("limited") is True)
lim_copy = [i for i, (_, rec) in enumerate(copy) if rec and rec.get("limited") is True]
spills = [rec.get("n") for _, rec in out
          if rec and rec.get("src") == "audit" and rec.get("ev") == "spill" and isinstance(rec.get("n"), int)]
problems = []
last = max(spills) if spills else 0
if not spills:
    problems.append("no spill checkpoint on stdout, and %d limited records in the copy" % len(lim_copy))
else:
    if len(lim_copy) > last:
        problems.append("%d limited records in the copy, the last checkpoint on stdout covers %d: "
                        "records were written before their checkpoint" % (len(lim_copy), last))
    elif len(lim_copy) + lim_out > last:
        problems.append("%d limited records (%d in the copy, %d on stdout), the last checkpoint covers %d"
                        % (len(lim_copy) + lim_out, len(lim_copy), lim_out, last))
if problems:
    print("; ".join(problems))
    sys.exit(1)
if len(lim_copy) < 3:
    print("only %d limited records reached the copy before the kill: nothing to remove" % len(lim_copy))
    sys.exit(77)

as_left, _ = run_verify(copy_path)
gone = set(lim_copy[-3:])
cut_path = os.path.join(top, "copy-cut.log")
with open(cut_path, "wb") as f:
    for i, (line, _) in enumerate(copy):
        if i not in gone:
            f.write(line + b"\n")
rc, said = run_verify(cut_path)
if rc != 1:
    print("verify-audit.py exits %d, not 1, on the copy without its last 3 limited records: %s"
          % (rc, " ".join(said.split())[-160:]))
    sys.exit(1)
print("killed after %d of %d commands: %d checkpoint(s), the last covers %d limited records; %d are in the copy "
      "and %d on stdout; verify-audit.py exits %d on the pair as left, 1 without the copy's last 3 limited records"
      % (len(ours), count, len(spills), last, len(lim_copy), lim_out, as_left))
sys.exit(0)
