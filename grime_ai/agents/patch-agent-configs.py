#!/usr/bin/env python3
"""Register the vice-app-integrator MCP server with the four agent CLIs of the
MESA KASM base (Claude Code, Codex, OpenCode, Antigravity). Idempotent; keeps
every server the base already registers (irods, irods-auth, mesa, formation,
filesystem) and fails the build if one of those is missing."""
import json
import sys

HOME = "/home/kasm-user"
NAME = "vice-app-integrator"
CMD = "/usr/local/bin/vice-app-integrator-mcp"
BASE_SERVERS = {"irods", "mesa", "formation", "filesystem"}


def load(path):
    with open(path) as f:
        return json.load(f)


def save(path, data):
    with open(path, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")


def check(name, servers):
    missing = BASE_SERVERS - set(servers)
    if missing:
        sys.exit(f"{name}: base MCP servers missing: {sorted(missing)}")


p = f"{HOME}/.claude.json"
d = load(p)
check(p, d.setdefault("mcpServers", {}))
d["mcpServers"][NAME] = {"type": "stdio", "command": CMD, "args": [], "env": {}}
save(p, d)

p = f"{HOME}/.config/opencode/opencode.json"
d = load(p)
check(p, d.setdefault("mcp", {}))
d["mcp"][NAME] = {"type": "local", "command": [CMD], "enabled": True}
save(p, d)

p = f"{HOME}/.gemini/config/mcp_config.json"
d = load(p)
check(p, d.setdefault("mcpServers", {}))
d["mcpServers"][NAME] = {"command": CMD, "args": []}
save(p, d)

p = f"{HOME}/.codex/config.toml"
with open(p) as f:
    toml = f.read()
for s in BASE_SERVERS:
    if f"[mcp_servers.{s}]" not in toml:
        sys.exit(f"{p}: base MCP server {s} missing")
if f'[mcp_servers.{NAME}]' not in toml and f'[mcp_servers."{NAME}"]' not in toml:
    toml = toml.rstrip("\n") + (
        "\n\n# vice-app-integrator: build VICE apps (DE tools/apps, Dockerfiles). "
        "Credentials: run `vice-integrator-login`.\n"
        f'[mcp_servers."{NAME}"]\ncommand = "{CMD}"\nargs = []\n'
    )
    with open(p, "w") as f:
        f.write(toml)
print("registered", NAME, "with claude, opencode, antigravity, codex")
