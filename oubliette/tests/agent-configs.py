#!/usr/bin/python3 -I
"""agent-configs.py — the managed agent configs of the Oubliette agent image.

Helper of oubliette/test-oubliette.sh (agent mode), run as uid 1000 inside the
image. It parses the root-owned files that fix where Claude Code, Codex and
OpenCode send prompts and which tools they may start:

    /etc/claude-code/managed-settings.json   /etc/claude-code/managed-mcp.json
    /etc/codex/requirements.toml             /etc/codex/managed_config.toml
    /etc/opencode/opencode.json

and requires, structurally (JSON and TOML are parsed; nothing is grepped for):

  * every value that is a URL (any key but "$schema") points at loopback, and
    each agent names http://127.0.0.1:11434 at least once;
  * Claude Code: custom endpoint on loopback, managed hooks and managed MCP
    only, the audit hook on PreToolUse, PostToolUse, PostToolUseFailure and
    PermissionDenied, WebFetch and WebSearch denied;
  * Codex: the default provider is not the built-in "openai", and the audit
    hook is registered;
  * OpenCode (v1 keys): enabled_providers is ["ollama"], sharing and
    auto-update off, an audit plugin that exists and is root-owned;
  * every MCP server is a local stdio command that is root-owned, outside the
    home, and never rooted at ~/data-store (the volume VICE uploads).

Prints one line per problem and exits 1, or a one-line summary and exits 0.
"""
import json
import os
import re
import sys
import tomllib
from urllib.parse import urlsplit

ENDPOINT = ("127.0.0.1", 11434)
LOOPBACK = {"127.0.0.1", "localhost", "::1"}
URL = re.compile(r"^(?:https?|wss?)://\S+$")
HOOK = "audit-hook"
HOME = "/home/kasm-user"

problems = []
urls = {}        # file -> [(key path, url)]


def load(path):
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as err:
        problems.append("%s: %s" % (path, err.strerror))
        return None, ""
    st = os.stat(path)
    if st.st_uid != 0 or os.access(path, os.W_OK):
        problems.append("%s: owned by uid %d, writable by the session user: %s" % (path, st.st_uid, os.access(path, os.W_OK)))
    text = data.decode("utf-8", "replace")
    try:
        return (tomllib.loads(text) if path.endswith(".toml") else json.loads(text)), text
    except ValueError as err:
        problems.append("%s: does not parse: %s" % (path, err))
        return None, text


def walk(node, where, path):
    if isinstance(node, dict):
        for key, value in node.items():
            if key != "$schema":
                walk(value, "%s.%s" % (where, key), path)
    elif isinstance(node, list):
        for i, value in enumerate(node):
            walk(value, "%s[%d]" % (where, i), path)
    elif isinstance(node, str) and URL.match(node):
        urls.setdefault(path, []).append((where.lstrip("."), node))


def loopback(url):
    try:
        return urlsplit(url).hostname in LOOPBACK
    except ValueError:
        return False


def names_endpoint(*paths):
    for path in paths:
        for _, url in urls.get(path, []):
            parts = urlsplit(url)
            if parts.hostname in LOOPBACK and parts.port == ENDPOINT[1]:
                return True
    return False


def root_owned_program(path, what):
    if not os.path.isabs(path):
        problems.append("%s: command %r is not an absolute path" % (what, path))
        return
    real = os.path.realpath(path)
    if real.startswith(HOME + "/") or path.startswith(HOME + "/"):
        problems.append("%s: command %s is in the user-writable home" % (what, path))
    try:
        st = os.stat(real)
    except OSError as err:
        problems.append("%s: command %s: %s" % (what, path, err.strerror))
        return
    if st.st_uid != 0 or os.access(real, os.W_OK):
        problems.append("%s: command %s is not root-owned and read-only for the session user" % (what, real))


def mcp_server(what, name, command, args, has_url):
    if has_url:
        problems.append("%s: MCP server %s is remote (has a url)" % (what, name))
    if not command:
        problems.append("%s: MCP server %s has no command" % (what, name))
        return
    root_owned_program(command, "%s MCP server %s" % (what, name))
    if any("data-store" in str(a) for a in args):
        problems.append("%s: MCP server %s is rooted at the uploaded volume: %s" % (what, name, args))
    if name == "filesystem" and HOME + "/workspace" not in [str(a) for a in args]:
        problems.append("%s: filesystem MCP server is not rooted at %s/workspace: %s" % (what, HOME, args))


# ---- Claude Code -----------------------------------------------------------------
C_SET, C_MCP = "/etc/claude-code/managed-settings.json", "/etc/claude-code/managed-mcp.json"
settings, _ = load(C_SET)
mcp, _ = load(C_MCP)
hooked = 0
if isinstance(settings, dict):
    walk(settings, "", C_SET)
    env = settings.get("env") if isinstance(settings.get("env"), dict) else {}
    if env.get("ANTHROPIC_BASE_URL") != "http://%s:%d" % ENDPOINT:
        problems.append("%s: env.ANTHROPIC_BASE_URL is %r" % (C_SET, env.get("ANTHROPIC_BASE_URL")))
    for key in ("allowManagedHooksOnly", "allowManagedMcpServersOnly"):
        if settings.get(key) is not True:
            problems.append("%s: %s is not true" % (C_SET, key))
    hooks = settings.get("hooks") if isinstance(settings.get("hooks"), dict) else {}
    for event in ("PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied"):
        if HOOK in json.dumps(hooks.get(event, "")):
            hooked += 1
        else:
            problems.append("%s: no audit hook on %s" % (C_SET, event))
    deny = (settings.get("permissions") or {}).get("deny") or []
    for tool in ("WebFetch", "WebSearch"):
        if not any(isinstance(d, str) and d.split("(")[0] == tool for d in deny):
            problems.append("%s: permissions.deny does not list %s" % (C_SET, tool))
if isinstance(mcp, dict):
    walk(mcp, "", C_MCP)
    for name, server in (mcp.get("mcpServers") or {}).items():
        if isinstance(server, dict):
            mcp_server("Claude Code", name, server.get("command"), server.get("args") or [], "url" in server)
if not names_endpoint(C_SET):
    problems.append("Claude Code: no URL at 127.0.0.1:11434 in %s" % C_SET)

# ---- Codex -------------------------------------------------------------------------
X_REQ, X_CFG = "/etc/codex/requirements.toml", "/etc/codex/managed_config.toml"
req, req_text = load(X_REQ)
cfg, cfg_text = load(X_CFG)
provider = None
for path, doc in ((X_REQ, req), (X_CFG, cfg)):
    if isinstance(doc, dict):
        walk(doc, "", path)
        provider = doc.get("model_provider", provider)
        for name, server in (doc.get("mcp_servers") or {}).items():
            if isinstance(server, dict) and ("command" in server or "url" in server):
                mcp_server("Codex", name, server.get("command"), server.get("args") or [], "url" in server)
if provider in (None, "", "openai"):
    problems.append("Codex: model_provider is %r: plain `codex` would use the built-in OpenAI provider" % provider)
if HOOK not in req_text + cfg_text:
    problems.append("Codex: the audit hook is not named in %s or %s" % (X_REQ, X_CFG))
if not names_endpoint(X_REQ, X_CFG):
    problems.append("Codex: no provider base_url at 127.0.0.1:11434")

# ---- OpenCode ----------------------------------------------------------------------
O_CFG = "/etc/opencode/opencode.json"
oc, _ = load(O_CFG)
plugins = 0
if isinstance(oc, dict):
    walk(oc, "", O_CFG)
    if oc.get("enabled_providers") != ["ollama"]:
        problems.append("%s: enabled_providers is %r, expected [\"ollama\"]" % (O_CFG, oc.get("enabled_providers")))
    if oc.get("share") != "disabled":
        problems.append("%s: share is %r" % (O_CFG, oc.get("share")))
    if oc.get("autoupdate") is not False:
        problems.append("%s: autoupdate is %r" % (O_CFG, oc.get("autoupdate")))
    for entry in oc.get("plugin") or []:
        path = entry[len("file://"):] if isinstance(entry, str) and entry.startswith("file://") else entry
        if not isinstance(path, str) or not os.path.isfile(path):
            problems.append("%s: plugin %r is not a file in the image" % (O_CFG, entry))
        elif os.stat(path).st_uid != 0 or os.access(path, os.W_OK):
            problems.append("%s: plugin %s is not root-owned and read-only for the session user" % (O_CFG, path))
        else:
            plugins += 1
    if not plugins:
        problems.append("%s: no audit plugin" % O_CFG)
    for name, server in (oc.get("mcp") or {}).items():
        if isinstance(server, dict):
            command = server.get("command") or []
            command = command if isinstance(command, list) else [command]
            mcp_server("OpenCode", name, command[0] if command else None, command[1:],
                       "url" in server or server.get("type") == "remote")
if not names_endpoint(O_CFG):
    problems.append("OpenCode: no provider URL at 127.0.0.1:11434 in %s" % O_CFG)

# ---- every URL, in every file ----------------------------------------------------------
total = 0
for path, found in urls.items():
    for where, url in found:
        total += 1
        if not loopback(url):
            problems.append("%s: %s is not loopback: %s" % (path, where, url))

if problems:
    print("\n".join(problems))
    sys.exit(1)
print("ok: %d URL values, all loopback; audit hook on %d Claude Code events and in Codex; %d OpenCode audit plugin(s); "
      "MCP servers local, root-owned, off the uploaded volume" % (total, hooked, plugins))
