#!/usr/bin/python3 -I
"""check-spill.py DIR N — what four forwarders did with a burst over the rate limit.

Helper of oubliette/test-oubliette.sh (check "static forwarder never drops a
rate-limited record"). The test runs the shipped forwarder four times on
scratch spools under DIR and appends the same N records to each exec.log, with
the commands `date +oubf1` ... `date +oubfN`, more than the rate limit lets
through at once:

  DIR/full     --copy <a file on a full filesystem>   every write fails
  DIR/nodir    --copy <a file>/audit.log              a path under a non-directory (ENOTDIR)
  DIR/fifo     --copy <a FIFO nobody reads>           opening it must not block
  DIR/capped   --copy DIR/capped/copy.log --spill-max CAP (CAP in DIR/capped/cap)

DIR/<case>/out is the forwarder's stdout, which in a session is the container
log. Required of every case:

  * every line is "MESA_AUDIT v1 " and one JSON object with t, seq and ev;
  * each of the N commands has a record, the ones over the limit with
    "limited": true, and at least one is over the limit (else exit 77);
  * a limited record is in one place only; seq numbers have no gap;
  * the first `suppressed` summary has n == in_copy + on_log + unrecorded,
    unrecorded == 0, and in_copy / on_log equal to the limited records
    actually found in the copy / on stdout before it;
  * stdout has `spill` checkpoints, and the last one counts every limited
    record of the run, whichever place it went to;
  * the repository's verify-audit.py, which the test ran on that stdout and
    that copy (an empty file where there is no copy), exited 0: its status is
    in DIR/<case>/verify.rc, its output in verify.out.

full, nodir, fifo: nothing can go to the copy, so every record is on stdout
and in_copy is 0. nodir and fifo: stdout also says, once, that the copy is not
a regular file (a path that cannot be a file, and a path that is a FIFO, are
both caught at the open); full does not (its writes fail, its open does not).
capped: limited records fill the copy up to CAP bytes (plus the batch that
crosses it), the rest are limited on stdout; a record that is not limited is
in both.

Prints one line, a part per case, and exits 0; or what is wrong, and exits 1.
"""
import json
import os
import sys

PREFIX = b"MESA_AUDIT v1 "
CASES = ("full", "nodir", "fifo", "capped")

if len(sys.argv) != 3 or not sys.argv[2].isdigit():
    sys.exit("usage: check-spill.py DIR N")
top, count = sys.argv[1], int(sys.argv[2])
want = {"date +oubf%d" % i for i in range(1, count + 1)}


def load(path, problems, what):
    """[(record, raw line length)] of a file of MESA_AUDIT lines."""
    recs = []
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except OSError as err:
        problems.append("%s: cannot read: %s" % (what, err.strerror))
        return recs
    bad = 0
    for line in raw.split(b"\n"):
        if not line:
            continue
        rec = None
        if line.startswith(PREFIX):
            try:
                rec = json.loads(line[len(PREFIX):].decode("utf-8"))
            except ValueError:
                rec = None
        if (not isinstance(rec, dict) or not isinstance(rec.get("ev"), str) or "t" not in rec
                or not isinstance(rec.get("seq"), int) or rec.get("limited") not in (None, True)):
            bad += 1
            continue
        recs.append((rec, len(line) + 1))
    if bad:
        problems.append("%s: %d lines are not one MESA_AUDIT JSON object with t, seq and ev" % (what, bad))
    return recs


def ours(recs):
    """cmd -> [limited?, ...] for the burst's commands among recs."""
    found = {}
    for rec, _ in recs:
        if rec.get("ev") == "cmd" and rec.get("src") == "exec" and rec.get("cmd") in want:
            found.setdefault(rec["cmd"], []).append(bool(rec.get("limited")))
    return found


def check(case):
    problems = []
    d = os.path.join(top, case)
    out = load(os.path.join(d, "out"), problems, "stdout")
    capped = case == "capped"
    copy = load(os.path.join(d, "copy.log"), problems, "copy") if capped else []
    if problems:
        return problems, ""
    if not out:
        return ["nothing on stdout: the forwarder did not start, or is stuck"], ""

    on_out, in_copy = ours(out), ours(copy)
    missing = want - set(on_out) - set(in_copy)
    if missing:
        problems.append("%d of the %d commands have no record anywhere" % (len(missing), count))
    twice = [c for c, v in list(on_out.items()) + list(in_copy.items()) if len(v) > 1]
    if twice:
        problems.append("%d commands are recorded twice in one place" % len(twice))
    lim_out = {c for c, v in on_out.items() if v[0]}
    lim_copy = {c for c, v in in_copy.items() if v[0]}
    if lim_out & lim_copy:
        problems.append("%d limited records are both on stdout and in the copy" % len(lim_out & lim_copy))
    if not capped:
        if set(on_out) != want and not missing:
            problems.append("%d commands are not on stdout" % len(want - set(on_out)))
    else:
        plain = (set(on_out) - lim_out) | (set(in_copy) - lim_copy)
        both = [c for c in plain if c not in on_out or c not in in_copy or on_out[c][0] or in_copy[c][0]]
        if both:
            problems.append("%d records that are not limited are not in both stdout and the copy" % len(both))
        try:
            with open(os.path.join(d, "cap")) as f:
                cap = int(f.read().strip())
        except (OSError, ValueError):
            cap = 0
        sizes = [size for rec, size in copy if rec.get("limited")]
        # records go to the copy a batch at a time: the batch that crosses the cap is still taken
        if sum(sizes) > cap + 256 * max(sizes or [0]):
            problems.append("%d bytes of limited records in the copy, --spill-max is %d" % (sum(sizes), cap))
        if not lim_copy and (lim_out or missing):
            problems.append("no limited record went to the copy although it is writable and under --spill-max")
        if lim_copy and not lim_out and not missing:
            problems.append("--spill-max %d was not reached by %d limited records (%d bytes): the fall-back to "
                            "stdout was not exercised" % (cap, len(lim_copy), sum(sizes)))
    odd = sum(1 for rec, _ in out if rec.get("ev") == "tamper"
              and rec.get("detail") == "audit copy is not a regular file")
    want_odd = 1 if case in ("nodir", "fifo") else 0
    if odd != want_odd:
        problems.append("%d tamper lines saying 'audit copy is not a regular file', expected %d" % (odd, want_odd))

    # checkpoints: every limited record is counted and hashed on stdout, wherever it went
    spills = [rec for rec, _ in out if rec.get("src") == "audit" and rec.get("ev") == "spill"]
    limited_all = sum(1 for rec, _ in out + copy if rec.get("limited"))
    if not spills:
        problems.append("no spill checkpoint on stdout for %d limited records" % limited_all)
    else:
        last = max(spills, key=lambda r: r.get("n") if isinstance(r.get("n"), int) else -1)
        if last.get("n") != limited_all or not isinstance(last.get("sha256"), str):
            problems.append("the last spill checkpoint says n %r, the run has %d limited records"
                            % (last.get("n"), limited_all))
    try:
        with open(os.path.join(d, "verify.rc")) as f:
            rc = f.read().strip()
    except OSError:
        rc = "not run"
    if rc != "0":
        said = ""
        try:
            with open(os.path.join(d, "verify.out"), errors="replace") as f:
                said = next((line.strip() for line in f if "MISMATCH" in line or "rror" in line), "")
        except OSError:
            pass
        problems.append("verify-audit.py on this stdout and copy: exit %s %s" % (rc, said[:160]))

    # seq: every number once the two places are put together, the same record where both have it
    by_seq = {}
    for rec, _ in out + copy:
        key = (rec.get("src"), rec.get("ev"), rec.get("cmd"))
        if by_seq.setdefault(rec["seq"], key) != key:
            problems.append("seq %d names two different records" % rec["seq"])
            break
    if by_seq:
        gaps = set(range(1, max(by_seq) + 1)) - set(by_seq)
        if gaps:
            problems.append("%d seq numbers up to %d are in neither place (first: %d): records were dropped"
                            % (len(gaps), max(by_seq), min(gaps)))

    # the first summary, and the limited records written before it
    at = next((i for i, (rec, _) in enumerate(out) if rec.get("ev") == "suppressed"), None)
    if at is None:
        problems.append("no suppressed summary on stdout")
    else:
        s = out[at][0]
        nums = {k: s.get(k) for k in ("n", "in_copy", "on_log", "unrecorded")}
        if not all(isinstance(v, int) and not isinstance(v, bool) for v in nums.values()):
            problems.append("the suppressed summary lacks n, in_copy, on_log or unrecorded: %r" % nums)
        else:
            seen_out = sum(1 for rec, _ in out[:at] if rec.get("limited"))
            seen_copy = sum(1 for rec, _ in copy if rec.get("limited") and rec["seq"] < s["seq"])
            if nums["n"] != nums["in_copy"] + nums["on_log"] + nums["unrecorded"]:
                problems.append("summary: n %(n)d is not in_copy %(in_copy)d + on_log %(on_log)d + unrecorded %(unrecorded)d" % nums)
            if nums["unrecorded"]:
                problems.append("summary: %d records unrecorded" % nums["unrecorded"])
            if nums["on_log"] != seen_out:
                problems.append("summary: on_log %d, limited records on stdout before it: %d" % (nums["on_log"], seen_out))
            if nums["in_copy"] != seen_copy:
                problems.append("summary: in_copy %d, limited records in the copy before it: %d" % (nums["in_copy"], seen_copy))
    note = "%s %d + %d (%d)" % (case, len(lim_out), len(lim_copy), len(spills))
    if not problems and not (lim_out or lim_copy):
        return ["no record is marked limited: the burst never reached the rate limit"], "inconclusive"
    return problems, note


failed = inconclusive = False
notes, wrong = [], []
for case in CASES:
    problems, note = check(case)
    if note == "inconclusive":
        inconclusive = True
        wrong.append("%s: %s" % (case, problems[0]))
    elif problems:
        failed = True
        wrong.append("%s: %s" % (case, "; ".join(problems)))
    else:
        notes.append(note)
if wrong:
    print(" | ".join(wrong))
else:
    print("limited records on stdout + in the copy (checkpoints): %s; all %d commands recorded, summaries add up, "
          "verify-audit.py agrees, in each" % (", ".join(notes), count))
sys.exit(1 if failed else 77 if inconclusive else 0)
