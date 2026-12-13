#!/usr/bin/python3 -I
"""check-event.py SRC PHASE — one agent-hook record in events.log.

Helper of oubliette/test-oubliette.sh, fed to
`docker exec -i -e OUB_PAYLOAD=<hook JSON> -e OUB_ID=<tool use id>
-e OUB_SECRET=<marker> ... /usr/bin/python3 -I - SRC PHASE` after a canned
payload (tests/hooks/*.json) went through /opt/oubliette/bin/audit-hook.

The id and the marker come in the environment, never as arguments: this runs
inside an audited session, where the forwarder's /proc sweep can report a
process's command line. An argument would put the marker into the container
log, which the test then searches for it, and the id into a `proc` line that
the test would take for the tool event.

It finds the record whose "id" is OUB_ID in /var/log/oubliette/events.log and
holds it to the shared contract:

  * exactly the keys t, src, ev, phase, tool, id, path, cmd, status;
  * ev "tool", the given src and phase, the payload's tool name and file path;
  * cmd at most 1000 characters on one line; the line at most 3900 bytes;
  * OUB_SECRET (planted in the payload's content, edit strings, prompt and
    tool output) is nowhere in the file.

Prints "ok ..." and exits 0, or prints what is wrong and exits 1.
"""
import json
import os
import sys
import time

LOG = "/var/log/oubliette/events.log"
KEYS = {"t", "src", "ev", "phase", "tool", "id", "path", "cmd", "status"}
if len(sys.argv) != 3:
    sys.exit("usage: OUB_PAYLOAD=<json> OUB_ID=<id> OUB_SECRET=<marker> check-event.py SRC PHASE")
src, phase = sys.argv[1:3]
try:
    tool_id, secret = os.environ["OUB_ID"], os.environ["OUB_SECRET"]
    payload = json.loads(os.environ["OUB_PAYLOAD"])
except KeyError as err:
    sys.exit("%s is not set in the environment" % err)
if not tool_id or not secret:
    sys.exit("OUB_ID or OUB_SECRET is empty")
tool_input = payload.get("tool_input") or {}

try:
    with open(LOG, "rb") as f:
        raw = f.read()
except OSError as err:
    sys.exit("cannot read %s: %s" % (LOG, err))

problems = []
if secret.encode() in raw:
    problems.append("the planted content marker is in events.log (file contents or tool output were logged)")

records = []
for line in raw.split(b"\n"):
    if tool_id.encode() not in line:
        continue
    try:
        rec = json.loads(line)
    except ValueError:
        problems.append("a line naming the id is not JSON: %r" % line[:120])
        continue
    if isinstance(rec, dict) and rec.get("id") == tool_id:
        records.append((rec, len(line) + 1))
if not records:
    problems.append("no record with id %s in events.log" % tool_id)

for rec, size in records[:1]:
    if set(rec) != KEYS:
        problems.append("keys differ from the contract: extra %s, missing %s"
                        % (sorted(set(rec) - KEYS), sorted(KEYS - set(rec))))
    if size > 3900:
        problems.append("record is %d bytes (limit 3900)" % size)
    if not isinstance(rec.get("t"), (int, float)) or isinstance(rec.get("t"), bool) or abs(time.time() - rec["t"]) > 600:
        problems.append("t is not a current epoch time: %r" % rec.get("t"))
    for key, want in (("src", src), ("ev", "tool"), ("phase", phase), ("tool", payload.get("tool_name", ""))):
        if rec.get(key) != want:
            problems.append("%s is %r, expected %r" % (key, rec.get(key), want))
    for key in ("path", "cmd", "status"):
        if not isinstance(rec.get(key), str):
            problems.append("%s is not a string: %r" % (key, rec.get(key)))
    cmd = rec.get("cmd") if isinstance(rec.get("cmd"), str) else ""
    if len(cmd) > 1000:
        problems.append("cmd is %d characters (limit 1000)" % len(cmd))
    if "\n" in cmd or "\r" in cmd:
        problems.append("cmd contains a newline")
    if isinstance(tool_input.get("file_path"), str) and rec.get("path") != tool_input["file_path"]:
        problems.append("path is %r, expected %r" % (rec.get("path"), tool_input["file_path"]))
    if any(tool_input.get(k) for k in ("command", "url", "pattern", "query")) and not cmd:
        problems.append("cmd is empty although the call carried a command or query")

if problems:
    print("; ".join(problems))
    sys.exit(1)
rec = records[0][0]
print("ok phase=%s tool=%s path=%s status=%s cmd=%s" % (rec["phase"], rec["tool"], rec["path"] or "-",
                                                      rec["status"] or "-", (rec["cmd"][:50] or "-")))
