#!/usr/bin/env python3
"""Check an Oubliette audit copy against the container log of the same analysis.

    verify-audit.py --log <container log> --copy <audit.log>

The container log is the analysis log (the DE's Logs tab, the saved `logs`
folder, `kubectl logs`, `docker logs`). The copy is
`<working directory>/.oubliette/audit.log`, which Save & Exit uploads. Use the
log and the copy of an analysis that has ended: taken from a running session,
one of the two can be ahead of the other.

Why it is needed: command records over the forwarder's rate limit are normally
written to the copy only ("limited":true), and the session user can edit the
copy. The forwarder therefore commits to them on the container log, which the
user can add lines to but cannot take lines from, BEFORE it writes them:

    {"src":"audit","ev":"spill","n":<count>,"sha256":"<hex>"}

`n` counts the rate-limited records since that forwarder started, and `sha256`
is over exactly those lines, in order of their sequence number, each with its
newline. This script collects the rate-limited records of each forwarder run
from the copy and the log together and checks:

 1. every checkpoint: the first n records hash to its digest;
 2. the count: no record is missing after the last checkpoint, and no
    rate-limited record exists that a checkpoint does not cover;
 3. the sequence numbers of the run, over log and copy together, have no hole.

Exit status: 0 when everything agrees; 1 when something does not, or cannot be
verified from this log; 2 on usage or unreadable input. A mismatch means the
copy and the log are not both what the forwarder wrote. It does not say who
changed them, and anyone in the session can cause one on purpose.
"""
import argparse
import hashlib
import json
import sys

MARK = b"MESA_AUDIT v1 "
SEQ_MAX = 10 ** 12
MARK_TRIES = 32             # marker positions tried in one line
CROWDED = object()          # parse(): more markers than that, none of them a record


def parse(line):
    """(raw record bytes, record) for an audit line; (raw, None) when it starts
    like one and is not JSON; (None, None) for any other line.

    A line can carry text in front of the record (a log timestamp, or something
    the session user wrote to the log without a newline), so the positions of
    the marker are tried, left to right. Only the first MARK_TRIES of them: a
    line of nothing but markers would otherwise take quadratic time. A line
    with more comes back as (raw, CROWDED) and counts as unverifiable, because
    a record could be hidden behind them."""
    first = at = line.find(MARK)
    tries = 0
    while at >= 0:
        tries += 1
        if tries > MARK_TRIES:
            return line[first:first + 200], CROWDED
        raw = line[at:]
        try:
            rec = json.loads(raw[len(MARK):].decode("utf-8"))
        except (ValueError, UnicodeDecodeError, RecursionError):
            rec = None
        if isinstance(rec, dict):
            return raw, rec
        at = line.find(MARK, at + 1)
    return (line[first:], None) if first >= 0 else (None, None)


class Run:
    def __init__(self, key):
        self.key = key
        self.seqs = {"log": set(), "copy": set()}
        self.limited = {}           # seq -> raw line
        self.clash = set()          # seqs with two different rate-limited records
        self.checkpoints = []       # (n, sha256, seq), from the log only
        self.bad_checkpoints = 0


def load(path, where, runs, order):
    """Read one file into runs. A run starts at a forwarder_start line with seq 1.
    Lines without a usable seq (PID 1's own, for one) belong to no run."""
    bad = odd = crowded = 0
    cur = None
    with open(path, "rb") as f:
        for line in f:
            raw, rec = parse(line.rstrip(b"\r\n"))
            if raw is None:
                continue
            if rec is None:
                bad += 1
                continue
            if rec is CROWDED:
                crowded += 1
                continue
            seq = rec.get("seq")
            if seq is None:
                continue
            if type(seq) is not int or not 1 <= seq <= SEQ_MAX:
                odd += 1
                continue
            if rec.get("src") == "audit" and rec.get("ev") == "forwarder_start" and seq == 1:
                key = (repr(rec.get("t")), repr(rec.get("pid")))
                if key not in runs:
                    runs[key] = Run(key)
                    order.append(key)
                cur = runs[key]
            if cur is None:
                continue
            cur.seqs[where].add(seq)
            if rec.get("limited") is True:
                if seq in cur.limited and cur.limited[seq] != raw:
                    cur.clash.add(seq)
                cur.limited[seq] = raw
            elif where == "log" and rec.get("src") == "audit" and rec.get("ev") == "spill":
                n, digest = rec.get("n"), rec.get("sha256")
                if type(n) is int and n > 0 and isinstance(digest, str):
                    cur.checkpoints.append((n, digest, seq))
                else:
                    cur.bad_checkpoints += 1
    return bad, odd, crowded


def holes(seqs):
    """(number of missing sequence numbers below the highest, the first few)."""
    missing, first, prev = 0, [], 0
    for s in sorted(seqs):
        if s - prev > 1:
            missing += s - prev - 1
            if len(first) < 5:
                first.append(prev + 1)
        prev = s
    return missing, first


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--log", required=True, help="the container (analysis) log")
    p.add_argument("--copy", required=True, help="the working-directory copy, .oubliette/audit.log")
    a = p.parse_args()
    runs, order = {}, []
    try:
        log_bad, log_odd, log_crowded = load(a.log, "log", runs, order)
        in_log = list(order)
        copy_bad, copy_odd, copy_crowded = load(a.copy, "copy", runs, order)
    except OSError as e:
        print("cannot read: %s" % e, file=sys.stderr)
        return 2
    if not in_log:
        print("no forwarder run found in the log: nothing to check the copy against", file=sys.stderr)
        return 2
    problems = 0

    def problem(msg):
        nonlocal problems
        problems += 1
        print("MISMATCH  " + msg)

    for n, what, where in ((log_bad, "start like an audit line and are not JSON", "log"),
                           (copy_bad, "start like an audit line and are not JSON", "copy"),
                           (log_odd, "carry an unusable sequence number", "log"),
                           (copy_odd, "carry an unusable sequence number", "copy")):
        if n:
            print("note      %d line(s) in the %s %s; they are left out" % (n, where, what))

    for n, where in ((log_crowded, "log"), (copy_crowded, "copy")):
        if n:
            problem("%d line(s) in the %s carry more than %d audit markers and cannot be checked"
                    % (n, where, MARK_TRIES))

    for key in order:
        run = runs[key]
        name = "forwarder run started t=%s pid=%s" % key
        limited = sorted(run.limited.items())
        count = len(limited)
        if key not in in_log:
            if count:
                problem("%s: in the copy and not in this log, with %d rate-limited record(s) "
                        "that cannot be verified" % (name, count))
            else:
                print("note      %s: in the copy and not in this log" % name)
            continue

        # 1. the checkpoints
        want = {}
        if run.bad_checkpoints:
            problem("%s: %d malformed checkpoint(s) on the log" % (name, run.bad_checkpoints))
        for n, digest, seq in run.checkpoints:
            if want.get(n, digest) != digest:
                problem("%s: two checkpoints for n=%d disagree" % (name, n))
            want[n] = digest
        if run.clash:
            problem("%s: %d sequence number(s) carry two different rate-limited records (first: %d)"
                    % (name, len(run.clash), min(run.clash)))
        h, checked, failed = hashlib.sha256(), 0, 0
        for i, (_, raw) in enumerate(limited, 1):
            h.update(raw + b"\n")
            if i in want:
                checked += 1
                if h.hexdigest() != want[i]:
                    failed += 1
                    if failed == 1:
                        problem("%s: the first %d rate-limited records do not match their checkpoint"
                                % (name, i))
        if failed > 1:
            print("          (%d checkpoints of this run do not match)" % failed)

        # 2. the count
        last = max(want) if want else 0
        if count < last:
            problem("%s: the checkpoints cover %d rate-limited records, %d are present (%d missing)"
                    % (name, last, count, last - count))
        elif count > last:
            problem("%s: %d rate-limited record(s) are covered by no checkpoint on this log; "
                    "they cannot be verified" % (name, count - last))

        # 3. no hole in the sequence over log and copy together
        seqs = run.seqs["log"] | run.seqs["copy"]
        missing, first = holes(seqs)
        if missing:
            problem("%s: %d sequence number(s) are in neither the log nor the copy (first: %s)"
                    % (name, missing, ", ".join(str(s) for s in first)))

        top_log = max(run.seqs["log"])
        top_copy = max(run.seqs["copy"]) if run.seqs["copy"] else 0
        if not run.seqs["copy"]:
            print("note      %s: no line of this run is in the copy" % name)
        elif top_copy != top_log:
            print("note      %s: the log ends at seq %d, the copy at seq %d. If either was taken "
                  "while the session was running, take both again after it has ended"
                  % (name, top_log, top_copy))
        only_log = len(run.seqs["log"] - run.seqs["copy"])
        if only_log and run.seqs["copy"]:
            print("note      %s: %d record(s) are on the log and not in the copy" % (name, only_log))
        print("checked   %s: %d records, %d rate-limited, %d checkpoint(s) compared"
              % (name, len(seqs), count, checked))

    if problems:
        print("\n%d problem(s): the copy and the log do not agree, or cannot be verified" % problems)
        return 1
    print("\nthe copy agrees with the log")
    return 0


if __name__ == "__main__":
    sys.exit(main())
