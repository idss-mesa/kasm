// Oubliette: OpenCode audit plugin. Installed root-owned as
// /opt/oubliette/opencode/opencode-audit.js and loaded by the managed config
// /etc/opencode/opencode.json ("plugin": ["file:///opt/oubliette/opencode/opencode-audit.js"]).
//
// It is the OpenCode counterpart of /opt/oubliette/bin/audit-hook: for every
// tool call it appends ONE record to /var/log/oubliette/events.log, which the
// forwarder (/usr/local/bin/oubliette-audit) turns into a "MESA_AUDIT v1" line.
//
// Record (one JSON object per line, one O_APPEND write, at most 3900 bytes):
//     t, src="opencode", ev="tool", phase, tool, id, path, cmd, status
//
// Only an allow-list of argument names is copied. File contents, edit strings,
// patches, prompts and tool output are never written.
//
// "tool.execute.before" throws when the record cannot be written, so an
// unlogged tool call does not run. OpenCode 1.19.4 calls "tool.execute.after"
// only for a call that returned; a call that threw leaves a "pre" record and
// no "post" record.
//
// No imports beyond node:fs, so nothing has to be installed at run time.
import { openSync, writeSync, closeSync, fstatSync, constants } from "node:fs"

const EVENTS_LOG = "/var/log/oubliette/events.log"
const MAX_RECORD = 3900 // bytes, newline included: one atomic append
const MAX_CMD = 1000 // characters
const MAX_PATH = 1024
const MAX_NAME = 200

// Argument names that hold a file path, and names that hold a command or a
// query. Nothing else is read ("content", "oldString", "newString", "prompt"
// and friends stay where they are).
const PATH_KEYS = ["filePath", "file_path", "path", "notebook_path", "source", "destination"]
const CMD_KEYS = ["command", "cmd", "pattern", "query", "url"]

const CONTROL = /[\u0000-\u001f\u007f\u0085\u2028\u2029]/g
const PATCH_FILE = /^\*\*\* (Add|Update|Delete) File: (.+)$/gm
const PATCH_MOVE = /^\*\*\* Move to: (.+)$/gm

function clean(value, limit) {
  if (typeof value !== "string") return ""
  return value.slice(0, limit * 4).replace(CONTROL, " ").slice(0, limit)
}

function asText(value) {
  if (typeof value === "string") return value
  if (Array.isArray(value) && value.every((v) => ["string", "number"].includes(typeof v))) return value.join(" ")
  return ""
}

// File names touched by an apply_patch body; never the hunks.
function patchSummary(text) {
  const files = []
  let first = ""
  for (const m of text.matchAll(PATCH_FILE)) {
    if (!first) first = m[2].trim()
    files.push(m[1].toLowerCase() + ":" + m[2].trim())
  }
  for (const m of text.matchAll(PATCH_MOVE)) files.push("move:" + m[1].trim())
  return [first, ("apply_patch " + files.join(" ")).trim()]
}

function fields(args) {
  const a = args && typeof args === "object" ? args : {}
  let path = ""
  for (const key of PATH_KEYS) {
    if (typeof a[key] === "string" && a[key]) {
      path = a[key]
      break
    }
  }
  let cmd = ""
  for (const key of CMD_KEYS) {
    cmd = asText(a[key])
    if (cmd) break
  }
  const patch = typeof a.patchText === "string" ? a.patchText : cmd.includes("*** Begin Patch") ? cmd : ""
  if (patch) {
    const [patchPath, summary] = patchSummary(patch)
    path = path || patchPath
    cmd = summary
  }
  return [clean(path, MAX_PATH), clean(cmd, MAX_CMD)]
}

// ASCII JSON line of at most MAX_RECORD bytes; cmd, then path, give way first.
function encode(record) {
  const line = () =>
    JSON.stringify(record).replace(/[\u007f-\uffff]/g, (c) => "\\u" + c.charCodeAt(0).toString(16).padStart(4, "0")) + "\n"
  for (const key of ["cmd", "path", "tool", "id"]) {
    if (line().length <= MAX_RECORD) break
    // The longest prefix of this field that fits (a non-ASCII character costs
    // six bytes once escaped, so this cannot be computed).
    const full = record[key]
    let low = 0
    let high = full.length
    while (low < high) {
      const mid = Math.floor((low + high + 1) / 2)
      record[key] = full.slice(0, mid)
      if (line().length <= MAX_RECORD) low = mid
      else high = mid - 1
    }
    record[key] = full.slice(0, low)
  }
  const data = line()
  if (data.length > MAX_RECORD) throw new Error("record does not fit")
  return data
}

function append(line) {
  const flags = constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT | constants.O_NOFOLLOW
  const fd = openSync(EVENTS_LOG, flags, 0o600)
  try {
    if (!fstatSync(fd).isFile()) throw new Error("not a regular file")
    const data = Buffer.from(line, "ascii")
    if (writeSync(fd, data, 0, data.length) !== data.length) throw new Error("short write")
  } finally {
    closeSync(fd)
  }
}

function record(phase, input, args, status) {
  const [path, cmd] = fields(args)
  append(
    encode({
      t: Math.round(Date.now()) / 1000,
      src: "opencode",
      ev: "tool",
      phase,
      tool: clean(input && input.tool, MAX_NAME),
      id: clean(input && input.callID, MAX_NAME),
      path,
      cmd,
      status,
    }),
  )
}

const server = async () => {
  return {
    "tool.execute.before": async (input, output) => {
      try {
        record("pre", input, output && output.args, "")
      } catch (err) {
        throw new Error("oubliette: tool call blocked, the audit record could not be written (" + ((err && err.code) || "error") + ")")
      }
    },
    "tool.execute.after": async (input, output) => {
      try {
        // The bash tool reports its exit status in metadata.exit; nothing else
        // of the result is read.
        const exit = output && output.metadata ? output.metadata.exit : undefined
        const status = Number.isInteger(exit) && exit !== 0 ? String(exit) : "ok"
        record("post", input, input && input.args, status)
      } catch (err) {
        // The call has already happened; do not turn a logging failure into a
        // tool failure.
      }
    },
  }
}

// OpenCode 1.19.4 loads a file plugin through its default export: an object
// with an id and a server() that returns the hooks.
export default { id: "oubliette-audit", server }
