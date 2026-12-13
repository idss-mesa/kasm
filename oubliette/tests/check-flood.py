#!/usr/bin/python3 -I
"""check-flood.py N — the working-directory audit copy after a flood of commands.

Helper of oubliette/test-oubliette.sh, fed to
`docker exec -i -e OUB_MARK=<marker> ... /usr/bin/python3 -I - N` in a session
where `/bin/true <marker>-f1` ... `/bin/true <marker>-fN` and then
`/bin/true <marker>-hidden` were run in one burst, more than the forwarder's
rate limit lets onto the container log.

The marker comes in the environment, not as an argument: this runs inside the
audited session, and its own command line may be recorded.

It reads ~/data-store/.oubliette/audit.log and requires that

  * every line is "MESA_AUDIT v1 " followed by one JSON object with t and ev;
  * each of the N + 1 commands has a record (src exec, ev cmd, that exact cmd);
  * the ones kept off the container log say "limited": true, and nothing else
    does;
  * the last command, the one a flood would be used to hide, is among them.

Prints "ok found=<n> limited=<n> lines=<n>" and exits 0; prints what is wrong
and exits 1; exits 77 when no record is marked limited (the burst never
reached the rate limit, so nothing was shown).
"""
import json
import os
import sys

LOG = os.path.expanduser("~/data-store/.oubliette/audit.log")
PREFIX = b"MESA_AUDIT v1 "

if len(sys.argv) != 2 or not sys.argv[1].isdigit():
    sys.exit("usage: OUB_MARK=<marker> check-flood.py N")
count = int(sys.argv[1])
mark = os.environ.get("OUB_MARK", "")
if not mark:
    sys.exit("OUB_MARK is not set in the environment")

want = {"/bin/true %s-f%d" % (mark, i) for i in range(1, count + 1)}
hidden = "/bin/true %s-hidden" % mark
want.add(hidden)

try:
    with open(LOG, "rb") as f:
        raw = f.read()
except OSError as err:
    print("cannot read %s: %s" % (LOG, err))
    sys.exit(1)

lines = bad = 0
first_bad = ""
found = {}          # cmd -> limited?
limited_other = 0
for line in raw.split(b"\n"):
    if not line:
        continue
    lines += 1
    rec = None
    if line.startswith(PREFIX):
        try:
            rec = json.loads(line[len(PREFIX):].decode("utf-8"))
        except ValueError:
            rec = None
    if not isinstance(rec, dict) or not isinstance(rec.get("ev"), str) or "t" not in rec:
        bad += 1
        first_bad = first_bad or line[:120].decode("utf-8", "replace")
        continue
    limited = rec.get("limited")
    if limited not in (None, True):
        bad += 1
        first_bad = first_bad or line[:120].decode("utf-8", "replace")
        continue
    if rec.get("ev") == "cmd" and rec.get("src") == "exec" and rec.get("cmd") in want:
        found[rec["cmd"]] = found.get(rec["cmd"], False) or bool(limited)
    elif limited and rec.get("ev") != "cmd":
        limited_other += 1

problems = []
if bad:
    problems.append("%d of %d lines are not one MESA_AUDIT JSON object (first: %s)" % (bad, lines, first_bad))
missing = want - set(found)
if missing:
    problems.append("%d of the %d commands have no record in the copy%s"
                    % (len(missing), len(want), " (the last one among them)" if hidden in missing else ""))
if limited_other:
    problems.append("%d records other than commands are marked limited" % limited_other)
n_limited = sum(1 for v in found.values() if v)
if hidden in found and n_limited and not found[hidden]:
    problems.append("the last command of the burst is not marked limited although earlier ones are")

if problems:
    print("; ".join(problems))
    sys.exit(1)
if not n_limited:
    print("all %d commands are in the copy, none marked limited: the burst never reached the rate limit" % len(found))
    sys.exit(77)
print("ok found=%d limited=%d lines=%d" % (len(found), n_limited, lines))
