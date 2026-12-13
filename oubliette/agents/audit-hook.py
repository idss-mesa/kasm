#!/usr/bin/python3 -I
"""Oubliette agent audit hook. Installed root-owned as /opt/oubliette/bin/audit-hook.

Called by the managed hooks of Claude Code (/etc/claude-code/managed-settings.json)
and Codex (/etc/codex/requirements.toml) for every tool call:

    audit-hook --src claude|codex --phase pre|post|fail|denied   < hook JSON

It appends ONE record to /var/log/oubliette/events.log, which the forwarder
(/usr/local/bin/oubliette-audit) turns into a "MESA_AUDIT v1 {json}" line.

Record (one JSON object per line, one O_APPEND write, at most 3900 bytes):
    t, src, ev="tool", phase, tool, id, path, cmd, status

Only an allow-list of fields is copied out of the hook payload. File contents,
edit strings, patches, prompts and tool output are never written: the container
log is readable by the session owner and is saved to their Data Store.

Exit status: phase "pre" exits 2 (which blocks the tool call in both agents)
when the record cannot be written, so an unlogged tool call does not run.
Every other phase exits 0: the call has already happened.

"status" is the exit status when the agent reports one, else "ok" or "error".
Claude Code reports a failed call twice (phase "fail" and phase "post", both
with the status). Codex does not report a shell call's exit status; its
"post" record then carries an empty status.

-I keeps PYTHON* variables and the user's site-packages out of the hook.
"""
import json
import os
import re
import stat
import sys
import time

EVENTS_LOG = "/var/log/oubliette/events.log"
SOURCES = ("claude", "codex")
PHASES = ("pre", "post", "fail", "denied")

MAX_STDIN = 64 * 1024 * 1024   # a Write of a large file arrives whole on stdin
MAX_RECORD = 3900              # bytes, newline included: one atomic append
MAX_CMD = 1000                 # characters
MAX_PATH = 1024
MAX_NAME = 200

# tool_input keys that name a file, and keys that hold a command or a query.
# Nothing else is read from tool_input ("content", "old_string", "new_string",
# "prompt", "patch", "input" and friends stay where they are).
PATH_KEYS = ("file_path", "path", "notebook_path", "filePath", "source", "destination")
CMD_KEYS = ("command", "cmd", "pattern", "query", "url")
# Keys of a tool response that hold an exit status (never its output).
STATUS_KEYS = ("exit_code", "exitCode", "returncode", "code")

PATCH_FILE = re.compile(r"^\*\*\* (Add|Update|Delete) File: (.+)$", re.M)
PATCH_MOVE = re.compile(r"^\*\*\* Move to: (.+)$", re.M)
EXIT_CODE = re.compile(r"^\s*Exit code (\d{1,3})\b")
CONTROL = re.compile("[\\x00-\\x1f\\x7f\\x85\\u2028\\u2029]")


def clean(value, limit):
    """One line of text, control characters replaced by spaces, at most limit characters."""
    if not isinstance(value, str):
        return ""
    return CONTROL.sub(" ", value[: limit * 4])[:limit]


def as_text(value):
    """A command is a string (Claude Bash) or an argv list (Codex shell)."""
    if isinstance(value, str):
        return value
    if isinstance(value, list) and all(isinstance(v, (str, int, float)) for v in value):
        return " ".join(str(v) for v in value)
    return ""


def patch_summary(text):
    """File names touched by an apply_patch body; never the hunks."""
    files = ["%s:%s" % (op.lower(), name.strip()) for op, name in PATCH_FILE.findall(text)]
    files += ["move:%s" % name.strip() for name in PATCH_MOVE.findall(text)]
    first = PATCH_FILE.search(text)
    return (first.group(2).strip() if first else ""), "apply_patch " + " ".join(files)


def fields(payload, phase, src):
    tool = clean(payload.get("tool_name"), MAX_NAME)
    tool_id = clean(payload.get("tool_use_id"), MAX_NAME)
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        tool_input = {}

    path = ""
    for key in PATH_KEYS:
        if isinstance(tool_input.get(key), str) and tool_input[key]:
            path = tool_input[key]
            break

    cmd = ""
    for key in CMD_KEYS:
        cmd = as_text(tool_input.get(key))
        if cmd:
            break

    # Codex edits files with apply_patch: the patch text travels in "command"
    # (or inside a shell heredoc). Keep the file names, drop the contents.
    if "*** Begin Patch" in cmd:
        patch_path, cmd = patch_summary(cmd)
        path = path or patch_path
    elif tool == "apply_patch":
        cmd = "apply_patch"

    status = ""
    if phase == "post":
        status = "ok"
        response = payload.get("tool_response")
        if isinstance(response, dict):
            for key in STATUS_KEYS:
                value = response.get(key)
                if isinstance(value, bool):
                    continue
                if isinstance(value, int):
                    status = str(value) if value else "ok"
                    break
            if response.get("interrupted") is True or response.get("success") is False \
                    or response.get("isError") is True or response.get("is_error") is True:
                status = "error"
        elif isinstance(response, str) and src == "claude":
            # Claude Code 2.1.310 also fires PostToolUse for a call that failed or
            # was refused a permission; the response is then "Error: <text>".
            if response.startswith("Error:"):
                match = EXIT_CODE.match(response[6:70])
                status = match.group(1) if match else "error"
        elif isinstance(response, str):
            # Codex 0.164.0 hands a shell call's output over as a bare string,
            # with no exit status: the outcome is not known here.
            status = ""
    elif phase == "fail":
        status = "error"
        error = payload.get("error")
        if isinstance(error, str):
            match = EXIT_CODE.match(error)
            if match:
                status = match.group(1)

    return tool, tool_id, clean(path, MAX_PATH), clean(cmd, MAX_CMD), status


def encode(record):
    """ASCII JSON line of at most MAX_RECORD bytes; cmd, then path, give way first."""
    def line():
        return (json.dumps(record, ensure_ascii=True, separators=(",", ":")) + "\n").encode("ascii")

    for key in ("cmd", "path", "tool", "id"):
        if len(line()) <= MAX_RECORD:
            break
        # The longest prefix of this field that fits (a non-ASCII character
        # costs up to 12 bytes once escaped, so this cannot be computed).
        full, low, high = record[key], 0, len(record[key])
        while low < high:
            mid = (low + high + 1) // 2
            record[key] = full[:mid]
            if len(line()) <= MAX_RECORD:
                low = mid
            else:
                high = mid - 1
        record[key] = full[:low]
    data = line()
    if len(data) > MAX_RECORD:
        raise ValueError("record does not fit")
    return data


def append(line, log_path):
    # O_NONBLOCK: a FIFO put in the log's place fails at once and does not hang
    fd = os.open(log_path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK,
                 0o600)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError("not a regular file")
        if os.write(fd, line) != len(line):
            raise OSError("short write")
    finally:
        os.close(fd)


def parse_args(argv):
    src = phase = None
    log_path = EVENTS_LOG
    args = list(argv)
    while args:
        arg = args.pop(0)
        if arg == "--src" and args:
            src = args.pop(0)
        elif arg == "--phase" and args:
            phase = args.pop(0)
        elif arg == "--log" and args:      # tests only; the managed configs never pass it
            log_path = args.pop(0)
        else:
            raise ValueError("unknown argument %r" % arg)
    if src not in SOURCES or phase not in PHASES:
        raise ValueError("usage: audit-hook --src %s --phase %s" % ("|".join(SOURCES), "|".join(PHASES)))
    return src, phase, log_path


def main(argv):
    phase = "pre"  # an unusable command line must block, not pass
    try:
        src, phase, log_path = parse_args(argv)
        raw = sys.stdin.buffer.read(MAX_STDIN + 1)
        payload = None
        if len(raw) <= MAX_STDIN:
            try:
                payload = json.loads(raw.decode("utf-8", "replace"), strict=False)
            except ValueError:
                payload = None
        if isinstance(payload, dict):
            tool, tool_id, path, cmd, status = fields(payload, phase, src)
        else:
            # Still a record: a tool call happened and its payload was unreadable.
            tool, tool_id, path, cmd, status = "", "", "", "", "error"
        record = {"t": round(time.time(), 3), "src": src, "ev": "tool", "phase": phase,
                  "tool": tool, "id": tool_id, "path": path, "cmd": cmd, "status": status}
        append(encode(record), log_path)
    except Exception as err:  # noqa: BLE001 - any failure is the same outcome
        if phase == "pre":
            sys.stderr.write("oubliette: tool call blocked, the audit record could not be written (%s)\n"
                             % type(err).__name__)
            return 2
        sys.stderr.write("oubliette: audit record not written (%s)\n" % type(err).__name__)
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
