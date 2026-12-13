#!/usr/bin/python3 -I
"""Oubliette: structural check of every AI agent configuration in the image.

Installed as /opt/oubliette/bin/check-agent-configs (linked into
/usr/local/bin). install-agents.sh runs it at the end of the build; the image
tests can run it again against the finished image:

    check-agent-configs [--root DIR] [--home /home/kasm-user] [--model NAME]

It parses each config as JSON, JSONC or TOML, the managed ones under /etc and
whatever is in the home, and fails (exit 1) when:

  * a managed config is missing or does not parse, or a home config does not parse;
  * any endpoint in any of them (a provider base URL, an MCP server URL, any
    key that names a URL, host or endpoint) is not loopback;
  * an MCP server is remote (has a URL or a remote transport), wherever it points;
  * a stdio MCP server's program lives in the home;
  * a managed config does not name the local provider or the baked model;
  * an agent program is still in the home.

"$schema" keys are exempt, and comments are not data: they are dropped by the
parsers. This is a check of structure, not of behaviour; the offline tests
that watch what the agents connect to are a separate step.

--root prefixes every absolute path, for running against fixtures.
"""
import argparse
import ipaddress
import json
import os
import re
import sys
import tomllib
from urllib.parse import urlsplit

MANAGED = (
    "/etc/claude-code/managed-settings.json",
    "/etc/claude-code/managed-mcp.json",
    "/etc/codex/requirements.toml",
    "/etc/codex/managed_config.toml",
    "/etc/opencode/opencode.json",
)
# Other places an administrator or a base image can leave configuration.
SYSTEM_OPTIONAL = (
    "/etc/codex/config.toml",
    "/etc/opencode/opencode.jsonc",
    "/etc/claude-code/managed-settings.d",
)
# Relative to the home. Directories are searched one level for config files.
HOME_CONFIGS = (
    ".claude.json",
    ".claude/settings.json",
    ".claude/settings.local.json",
    ".mcp.json",
    ".codex/config.toml",
    ".config/opencode/opencode.json",
    ".config/opencode/opencode.jsonc",
    ".config/opencode/config.json",
    ".opencode/opencode.json",
    ".opencode/opencode.jsonc",
    ".gemini/settings.json",
    ".gemini/config/mcp_config.json",
    ".claude-code-router/config.json",
    ".config/aiverde",
    "workspace/.mcp.json",
    "workspace/.claude/settings.json",
    "workspace/.claude/settings.local.json",
    "workspace/.codex/config.toml",
    "workspace/opencode.json",
    "workspace/opencode.jsonc",
    "workspace/.opencode/opencode.json",
)
# Agent programs that must not be in the home (relative to it).
HOME_PROGRAMS = (
    ".npm-global/bin/claude", ".npm-global/bin/codex", ".npm-global/bin/opencode",
    ".npm-global/bin/ccr", ".npm-global/bin/gemini", ".npm-global/bin/mcp-server-filesystem",
    ".npm-global/lib/node_modules/@anthropic-ai/claude-code",
    ".npm-global/lib/node_modules/@openai/codex",
    ".npm-global/lib/node_modules/@musistudio/claude-code-router",
    ".npm-global/lib/node_modules/@modelcontextprotocol/server-filesystem",
    ".npm-global/lib/node_modules/@google/gemini-cli",
    ".npm-global/lib/node_modules/opencode-ai",
    ".opencode/bin/opencode",
    ".local/bin/agy", ".local/bin/claude", ".local/bin/codex", ".local/bin/opencode",
    ".local/bin/gemini", ".local/bin/ccr", ".local/bin/mcp-server-filesystem",
    ".local/share/claude/versions", ".claude/local",
    ".codex/packages", ".cache/antigravity",
    "bin/claude", "bin/codex", "bin/opencode",
)

MCP_TABLES = ("mcpServers", "mcp_servers", "mcp")
REMOTE_TRANSPORTS = ("http", "https", "sse", "remote", "streamable-http", "streamable_http", "streamablehttp", "ws", "websocket")
URL_KEY = re.compile(r"(url|uri|host|endpoint|baseurl|base_url|api_base|apibase|proxy)$", re.I)
URL_VALUE = re.compile(r"^[a-z][a-z0-9+.-]*://", re.I)
EXEMPT_KEYS = ("$schema",)


def strip_jsonc(text):
    """Remove // and /* */ comments and trailing commas, leaving strings alone."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1])
            i = j + 1
        elif text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            i = n if end < 0 else end + 2
        else:
            out.append(c)
            i += 1
    return re.sub(r",(\s*[}\]])", r"\1", "".join(out))


def load(path):
    raw = open(path, "rb").read()
    if path.endswith(".toml"):
        return tomllib.loads(raw.decode("utf-8"))
    text = raw.decode("utf-8")
    try:
        return json.loads(text)
    except ValueError:
        return json.loads(strip_jsonc(text))


def is_loopback(value):
    """True when a URL or host[:port] names this machine and nothing else."""
    text = value.strip()
    if not text:
        return True
    try:
        return ipaddress.ip_address(text.strip("[]")).is_loopback   # a bare address, such as ::1
    except ValueError:
        pass
    try:
        host = urlsplit(text if URL_VALUE.match(text) else "//" + text).hostname
    except ValueError:
        return False
    if not host:
        return False
    if host.lower() == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


class Report:
    def __init__(self):
        self.failures = []
        self.parsed = 0

    def fail(self, path, message):
        self.failures.append("%s: %s" % (path, message))


def check_mcp_table(report, path, where, table):
    for name, server in table.items():
        if not isinstance(server, dict):
            continue
        label = "%s.%s" % (where, name)
        kind = str(server.get("type", server.get("transport", ""))).lower()
        urls = [server[k] for k in ("url", "httpUrl", "serverUrl", "uri", "endpoint") if isinstance(server.get(k), str)]
        if urls or kind in REMOTE_TRANSPORTS:
            report.fail(path, "remote MCP server %s (%s)" % (label, urls[0] if urls else kind))
        command = server.get("command")
        program = command[0] if isinstance(command, list) and command else command
        if isinstance(program, str) and program and report.home and \
                os.path.normpath(program).startswith(report.home.rstrip("/") + "/"):
            report.fail(path, "MCP server %s runs a program from the home: %s" % (label, program))


def walk(report, path, node, where=""):
    if isinstance(node, dict):
        for key, value in node.items():
            if key in EXEMPT_KEYS:
                continue
            here = "%s.%s" % (where, key) if where else str(key)
            if key in MCP_TABLES and isinstance(value, dict):
                check_mcp_table(report, path, here, value)
            if isinstance(value, str):
                if str(key).lower() == "no_proxy":
                    # A list of hosts that bypass the proxy: each must be this machine.
                    if not all(is_loopback(part) for part in value.split(",")):
                        report.fail(path, "%s exempts a host that is not loopback: %s" % (here, value))
                elif (URL_KEY.search(str(key)) or URL_VALUE.match(value)) and not is_loopback(value):
                    # Prose (instructions) may mention a URL; an endpoint is one token.
                    if not re.search(r"\s", value.strip()):
                        report.fail(path, "%s is not loopback: %s" % (here, value))
            else:
                walk(report, path, value, here)
    elif isinstance(node, list):
        for index, value in enumerate(node):
            here = "%s[%d]" % (where, index)
            if isinstance(value, str):
                if URL_VALUE.match(value) and not value.startswith("file://") and not is_loopback(value):
                    report.fail(path, "%s is not loopback: %s" % (here, value))
            else:
                walk(report, path, value, here)


def check_file(report, path, shown):
    try:
        doc = load(path)
    except (OSError, ValueError, UnicodeDecodeError) as err:
        report.fail(shown, "does not parse (%s)" % err)
        return None
    report.parsed += 1
    walk(report, shown, doc)
    return doc


def config_files(path):
    if os.path.isdir(path):
        return sorted(os.path.join(path, n) for n in os.listdir(path)
                      if n.endswith((".json", ".jsonc", ".toml")))
    return [path] if os.path.isfile(path) else []


def get(doc, *keys):
    for key in keys:
        if not isinstance(doc, dict):
            return None
        doc = doc.get(key)
    return doc


def check_managed(report, docs, model):
    """The few values that make the managed configs mean "local model only"."""
    def want(path, what, value, expected):
        if value != expected:
            report.fail(path, "%s is %r, expected %r" % (what, value, expected))

    claude = docs.get(MANAGED[0])
    if claude is not None:
        path = MANAGED[0]
        base = get(claude, "env", "ANTHROPIC_BASE_URL")
        if not isinstance(base, str) or not base or not is_loopback(base):
            report.fail(path, "env.ANTHROPIC_BASE_URL is %r, expected a loopback URL" % base)
        want(path, "allowedProviders", claude.get("allowedProviders"), ["customEndpoint"])
        for key in ("allowManagedHooksOnly", "allowManagedMcpServersOnly"):
            want(path, key, claude.get(key), True)
        want(path, "permissions.disableBypassPermissionsMode", get(claude, "permissions", "disableBypassPermissionsMode"), "disable")
        deny = get(claude, "permissions", "deny") or []
        for tool in ("WebFetch", "WebSearch"):
            if tool not in deny:
                report.fail(path, "permissions.deny does not list %s" % tool)
        for event in ("PreToolUse", "PostToolUse"):
            if not get(claude, "hooks", event):
                report.fail(path, "no managed %s hook" % event)
        if model:
            want(path, "model", claude.get("model"), model)
            for key, value in (get(claude, "env") or {}).items():
                if key.endswith("_MODEL") and value != model:
                    report.fail(path, "env.%s is %r, expected %r" % (key, value, model))

    mcp = docs.get(MANAGED[1])
    if mcp is not None and not isinstance(mcp.get("mcpServers"), dict):
        report.fail(MANAGED[1], "no mcpServers table")

    req = docs.get(MANAGED[2])
    if req is not None:
        path = MANAGED[2]
        provider = req.get("model_provider")
        base = get(req, "model_providers", provider, "base_url")
        if not isinstance(base, str) or not base or not is_loopback(base):
            report.fail(path, "model_providers.%s.base_url is %r, expected a loopback URL" % (provider, base))
        want(path, "allow_managed_hooks_only", req.get("allow_managed_hooks_only"), True)
        want(path, "allowed_web_search_modes", req.get("allowed_web_search_modes"), ["disabled"])
        for event in ("PreToolUse", "PostToolUse"):
            if not get(req, "hooks", event):
                report.fail(path, "no managed %s hook" % event)

    codex = docs.get(MANAGED[3])
    if codex is not None:
        path = MANAGED[3]
        want(path, "model_provider", codex.get("model_provider"), get(req or {}, "model_provider"))
        want(path, "web_search", codex.get("web_search"), "disabled")
        if model:
            want(path, "model", codex.get("model"), model)

    opencode = docs.get(MANAGED[4])
    if opencode is not None:
        path = MANAGED[4]
        providers = opencode.get("enabled_providers")
        if not isinstance(providers, list) or len(providers) != 1:
            report.fail(path, "enabled_providers is %r, expected exactly one provider" % providers)
        else:
            name = providers[0]
            base = get(opencode, "provider", name, "options", "baseURL")
            if not isinstance(base, str) or not base or not is_loopback(base):
                report.fail(path, "provider.%s.options.baseURL is %r, expected a loopback URL" % (name, base))
            if model:
                want(path, "model", opencode.get("model"), "%s/%s" % (name, model))
                want(path, "small_model", opencode.get("small_model"), "%s/%s" % (name, model))
                listed = sorted((get(opencode, "provider", name, "models") or {}).keys())
                want(path, "provider.%s.models" % name, listed, [model])
        want(path, "share", opencode.get("share"), "disabled")
        for tool in ("webfetch", "websearch"):
            want(path, "permission.%s" % tool, get(opencode, "permission", tool), "deny")
        if not opencode.get("plugin"):
            report.fail(path, "no audit plugin listed")


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", default="", help="prefix for every absolute path (fixtures)")
    parser.add_argument("--home", default="/home/kasm-user")
    parser.add_argument("--model", default="", help="baked model name the managed configs must use")
    parser.add_argument("--no-managed", action="store_true",
                        help="do not require the managed configs (user variant, fixtures)")
    args = parser.parse_args(argv)

    report = Report()
    report.home = args.home
    root = args.root.rstrip("/")
    home = root + args.home

    docs = {}
    for path in MANAGED:
        real = root + path
        if not os.path.isfile(real):
            if not args.no_managed:
                report.fail(path, "managed config is missing")
            continue
        docs[path] = check_file(report, real, path)
    for path in SYSTEM_OPTIONAL:
        for real in config_files(root + path):
            check_file(report, real, real[len(root):])
    for rel in HOME_CONFIGS:
        for real in config_files(os.path.join(home, rel)):
            check_file(report, real, real[len(root):])
    if not args.no_managed:
        check_managed(report, docs, args.model)

    for rel in HOME_PROGRAMS:
        real = os.path.join(home, rel)
        if os.path.lexists(real):
            report.fail(real[len(root):], "agent program in the home")

    if report.failures:
        for line in report.failures:
            print("check-agent-configs: FAIL: %s" % line, file=sys.stderr)
        print("check-agent-configs: %d problem(s) in %d parsed file(s)" % (len(report.failures), report.parsed), file=sys.stderr)
        return 1
    print("check-agent-configs: OK (%d agent config files parsed; endpoints loopback, no remote MCP, no agent program in %s)"
          % (report.parsed, args.home))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
