#!/usr/bin/env python3
"""Create the KASM Ubuntu Oubliette DE tools and apps through the Terrain API.

    export VICE_INTEGRATOR_USERNAME=<cyverse-user>
    read -rs VICE_INTEGRATOR_PASSWORD && export VICE_INTEGRATOR_PASSWORD
    python3 register.py [--dry-run]                       # user tool + app
    python3 register.py --agent-only --admin [--dry-run]  # agent tool + app (DE admin)
    (--admin also needs DE_IMPLEMENTOR_EMAIL; DE_IMPLEMENTOR defaults to "CyVerse MESA")

Credentials come only from the environment (never argv). --dry-run signs in and
reads, but writes nothing.

  user:  tool mesa-kasm-oubliette <tag>              -> app "KASM Ubuntu Oubliette"
  agent: tool mesa-kasm-oubliette-agent <tag>-agent  -> app "KASM Ubuntu Oubliette (Agent)"

Rules this script keeps:

  * One image tag, one tool version. The tool version in tool-*.json is the full
    image tag. A rebuild (image_rev bump) is a new tool version and a new app
    version with the same label; an existing tool is never edited. Run again
    after changing the two tag fields in the JSON file.
  * The user tool has no admin-only field and always goes through POST /tools,
    so it stays private to the account that created it, also with --admin.
  * The agent tool needs a GPU request and a /dev/shm device, which only
    POST /admin/tools stores. A tool created there is PUBLIC at once: any DE
    user can build an app on it. Only the app is private.
  * Apps are created private and are meant to stay private. Access is granted
    by sharing the app with a CyVerse team in the DE, not by publishing it.
  * After creating or finding a tool, what Terrain stored is compared with the
    JSON file, top-level keys and container keys. The script stops before
    touching the app if the version, time limit, image, UID, port, GPU request
    or /dev/shm device differ; other differences are printed as warnings.

The "(Agent)" suffix is on purpose not the "(GPU)" suffix that the MESA
Portal's link_app_variants pairs: the two apps are separate cards.
"""
import argparse
import base64
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("TERRAIN_URL", "https://de.cyverse.org/terrain").rstrip("/")
HERE = os.path.dirname(os.path.abspath(__file__))
REFERENCES = ["https://github.com/idss-mesa/kasm/tree/main/oubliette"]
IMAGE_REPO = "harbor.cyverse.org/vice/mesa-kasm-oubliette"

APPS = {
    "user": {
        "tool_file": "tool-user.json",
        "name": "KASM Ubuntu Oubliette",
        "description": (
            "A monitored Ubuntu 24.04 desktop in the browser (KasmVNC) for work with sensitive data. "
            "The session is watermarked with your CyVerse username; commands you run are logged to the "
            "analysis log; clipboard and file transfer through the viewer are off; there is no sudo, "
            "browser, mail or chat client; the session resets after 8 hours. Python data-science stack "
            "(pandas, numpy, scipy, matplotlib, seaborn, scikit-learn) and the CyVerse Data Store tools "
            "(cyverse-login, gocmd). These controls deter and record; they do not contain data. Read "
            "https://github.com/idss-mesa/kasm/tree/main/oubliette before using it with regulated data."
        ),
    },
    "agent": {
        "tool_file": "tool-agent.json",
        "name": "KASM Ubuntu Oubliette (Agent)",
        "description": (
            "The KASM Ubuntu Oubliette desktop on one NVIDIA GPU, with Claude Code, Codex and OpenCode "
            "set up to use only a local model (Ollama on loopback, model baked into the image). The "
            "session is watermarked with your CyVerse username; commands and agent tool calls are "
            "logged to the analysis log; clipboard and file transfer through the viewer are off; there "
            "is no sudo, browser, mail or chat client; the session resets after 8 hours. These controls "
            "deter and record; they do not contain data. Read "
            "https://github.com/idss-mesa/kasm/tree/main/oubliette before using it with regulated data."
        ),
    },
}

# Container fields that only /admin/tools stores, and the caps the user tools
# API applies (apps.tools.private.* defaults in the DE apps service).
ADMIN_ONLY_KEYS = ("min_gpus", "max_gpus", "gpu_models", "container_devices",
                   "container_volumes", "container_volumes_from")
USER_MEMORY_CAP = 16 * 1024 ** 3
USER_TIME_CAP = 24 * 60 * 60

# Differences in these fields stop the run before the app is touched.
CRITICAL = ("version", "time_limit_seconds", "container.image", "container.uid",
            "container.container_ports", "container.min_gpus", "container.max_gpus",
            "container.gpu_models", "container.container_devices")

# Legacy CAS-proxy block: stored with extra keys and ignored by Kubernetes VICE,
# so only its presence is checked.
PRESENCE_ONLY = ("container.interactive_apps",)

MISSING = object()


def check_base_url():
    """Never send the password over plain HTTP, except to a loopback test stub."""
    u = urllib.parse.urlsplit(BASE)
    if u.scheme == "https":
        return
    if u.scheme == "http" and u.hostname in ("127.0.0.1", "localhost", "::1"):
        return
    sys.exit(f"TERRAIN_URL must be https (or http on loopback for a test stub), not {BASE!r}")


class Terrain:
    def __init__(self, user, password):
        req = urllib.request.Request(BASE + "/token/keycloak")
        cred = base64.b64encode(f"{user}:{password}".encode()).decode()
        req.add_header("Authorization", "Basic " + cred)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                self.token = json.load(r)["access_token"]
        except urllib.error.HTTPError as e:
            sys.exit(f"GET /token/keycloak -> HTTP {e.code}: sign-in to Terrain failed")
        except (urllib.error.URLError, OSError) as e:
            sys.exit(f"GET /token/keycloak: cannot reach {BASE}: {e}")

    def call(self, method, path, body=None, query=None):
        url = BASE + path + ("?" + urllib.parse.urlencode(query) if query else "")
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", "Bearer " + self.token)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            sys.exit(f"{method} {path} -> HTTP {e.code}: {e.read().decode(errors='replace')[:2000]}")
        except (urllib.error.URLError, OSError) as e:
            sys.exit(f"{method} {path}: cannot reach {BASE}: {e}")


def load_spec(variant):
    """Read a tool file and refuse one that breaks the rules above."""
    path = os.path.join(HERE, APPS[variant]["tool_file"])
    with open(path) as f:
        spec = json.load(f)
    image = spec.get("container", {}).get("image", {})
    problems = []
    if image.get("name") != IMAGE_REPO:
        problems.append(f"container.image.name is {image.get('name')!r}, expected {IMAGE_REPO!r}")
    if not spec.get("version") or spec.get("version") != image.get("tag"):
        problems.append(f"version {spec.get('version')!r} is not the image tag {image.get('tag')!r} "
                        "(one image tag, one tool version)")
    if image.get("tag") in (None, "", "latest"):
        problems.append("the image tag must be a versioned tag, never latest")
    if variant == "agent" and not str(image.get("tag", "")).endswith("-agent"):
        problems.append(f"the agent image tag {image.get('tag')!r} does not end in -agent")
    if variant == "user" and str(image.get("tag", "")).endswith("-agent"):
        problems.append(f"the user image tag {image.get('tag')!r} ends in -agent")
    if not isinstance(spec.get("time_limit_seconds"), int) or spec["time_limit_seconds"] <= 0:
        problems.append("time_limit_seconds must be a positive top-level integer")
    if spec.get("type") != "interactive" or spec.get("interactive") is not True:
        problems.append("type must be interactive with interactive: true")
    if "implementation" in spec:
        problems.append("no implementation block in the file: the contact address comes from the environment")
    if problems:
        sys.exit(f"{path}:\n  " + "\n  ".join(problems))
    return spec


def admin_reasons(spec):
    """Why this spec cannot be stored by the user tools API (empty: it can)."""
    c = spec["container"]
    why = [k for k in ADMIN_ONLY_KEYS if k in c]
    if c.get("memory_limit", 0) > USER_MEMORY_CAP:
        why.append("memory_limit above 16 GiB")
    if spec.get("time_limit_seconds", 0) > USER_TIME_CAP:
        why.append("time_limit_seconds above 24 h")
    if spec.get("restricted") is False:
        why.append("restricted: false")
    return why


def refuse_without_admin(spec, why):
    sys.exit(f"{spec['name']} needs --admin (a DE admin account): the user tools API does not store "
             f"{', '.join(why)}.\nNothing was created. Note that an admin-created tool is public at once.")


def _same(want, have):
    """True when Terrain's value covers the spec's. Extra keys on Terrain's side
    (ids, defaults) are fine; extra list items (a second port, another GPU
    model) are not."""
    if isinstance(want, dict):
        return isinstance(have, dict) and all(k in have and _same(v, have[k]) for k, v in want.items())
    if isinstance(want, list):
        if not isinstance(have, list) or len(want) != len(have):
            return False
        return all(any(_same(w, h) for h in have) for w in want)
    if isinstance(want, bool) or isinstance(have, bool):
        return want is have
    return want == have


def dropped_fields(spec, got):
    """(path, wanted, stored) for every field of the spec, top level and
    container, that Terrain did not store as requested."""
    bad = []

    def walk(want, have, prefix):
        for k, v in want.items():
            path = prefix + k
            if k not in have:
                bad.append((path, v, MISSING))
            elif path in PRESENCE_ONLY:
                continue
            elif isinstance(v, dict) and isinstance(have[k], dict):
                walk(v, have[k], path + ".")
            elif not _same(v, have[k]):
                bad.append((path, v, have[k]))

    walk({k: v for k, v in spec.items() if k != "container"}, got, "")
    container = got.get("container")
    walk(spec["container"], container if isinstance(container, dict) else {}, "container.")
    return bad


def is_critical(path):
    return any(path == c or path.startswith(c + ".") for c in CRITICAL)


def verify_tool(t, spec, tool_id, tool_file):
    """Compare the stored tool with the spec; stop on a critical difference."""
    got = t.call("GET", f"/tools/{tool_id}")
    bad = dropped_fields(spec, got)
    critical = []
    for path, want, have in bad:
        shown = "nothing" if have is MISSING else repr(have)
        if is_critical(path):
            critical.append(path)
            print(f"  MISMATCH {path}: the file has {want!r}, Terrain has {shown}")
        else:
            print(f"  WARNING  {path}: the file has {want!r}, Terrain has {shown}")
    if critical:
        sys.exit(
            f"tool {spec['name']} {spec['version']} ({tool_id}) differs from "
            f"{tool_file} in: {', '.join(critical)}.\n"
            "The app was not touched. A tool version is never edited in place: if the tool was "
            "registered for another image, bump image_rev (a new tag, tool version and app version); "
            "if Terrain dropped the field, the tool needs --admin."
        )
    if not bad:
        print("  stored tool matches the file (top-level and container fields)")
    return got


def admin_spec(spec):
    """/admin/tools requires an implementation block (implementor, contact
    email, test files). The email comes from the environment, so no address is
    committed with the tool specs."""
    email = os.environ.get("DE_IMPLEMENTOR_EMAIL", "").strip()
    if "@" not in email:
        sys.exit("--admin: set DE_IMPLEMENTOR_EMAIL (the contact address shown on the DE tool)")
    return {**spec, "implementation": {
        "implementor": os.environ.get("DE_IMPLEMENTOR", "CyVerse MESA"),
        "implementor_email": email,
        "test": {"input_files": [], "output_files": []},
    }}


def warn_public(spec):
    print(
        "\n"
        "  ************************************************************************\n"
        f"  WARNING: {spec['name']} {spec['version']} is created through /admin/tools.\n"
        "  A tool created there is PUBLIC as soon as it exists. There is no private\n"
        "  stage and no undo short of deleting the tool: every DE user can then build\n"
        "  their own app on this tool and image. Only the app this script creates is\n"
        "  private. Do not treat the tool, or the image, as an access control.\n"
        "  ************************************************************************\n",
        file=sys.stderr, flush=True)


def ensure_tool(t, variant, spec, dry, admin):
    """Find or create the tool, then check what Terrain stored."""
    why = admin_reasons(spec)
    via_admin = bool(why)
    if via_admin and not admin:
        refuse_without_admin(spec, why)
    if admin and not via_admin:
        print(f"{spec['name']}: no admin-only field, using POST /tools so the tool stays private")

    tool = None
    found = t.call("GET", "/tools", query={"search": spec["name"], "limit": 100})
    for cand in found.get("tools", []):
        if cand.get("name") == spec["name"] and cand.get("version") == spec["version"]:
            tool = cand
            print(f"tool exists: {spec['name']} {spec['version']} ({tool['id']})")
            break
    if tool is None:
        endpoint = "/admin/tools" if via_admin else "/tools"
        if via_admin:
            warn_public(spec)
            body = {"tools": [admin_spec(spec)]}  # fails the dry run too if the email is missing
        else:
            body = spec
        if dry:
            print(f"[dry-run] would POST {endpoint} {spec['name']} {spec['version']} "
                  f"(image {spec['container']['image']['name']}:{spec['container']['image']['tag']})")
            return {"id": "DRY-RUN", **spec}
        res = t.call("POST", endpoint, body)
        if via_admin:
            ids = res.get("tool_ids") or ([res["id"]] if "id" in res else [])
            if not ids:
                sys.exit(f"POST /admin/tools returned no tool id: {res}")
            tool = {"id": ids[0], **spec}
        else:
            tool = res
        print(f"tool created: {spec['name']} {spec['version']} ({tool['id']})"
              + ("  PUBLIC" if via_admin else "  private"))
    got = verify_tool(t, spec, tool["id"], APPS[variant]["tool_file"])
    if not via_admin and got.get("is_public"):
        print(f"  WARNING  tool {tool['id']} is public; the user tool is meant to stay private")
    return {**spec, "id": tool["id"]}


def app_tool(tool):
    return {"id": tool["id"], "name": tool["name"], "version": tool["version"],
            "type": "interactive", "interactive": True}


def ensure_app(t, variant, tool, dry):
    """Find or create the private app; add an app version when the app exists
    but has none labelled with this tool version (a rebuild)."""
    cfg = APPS[variant]
    label = tool["version"]
    body = {
        "name": cfg["name"],
        "description": cfg["description"],
        "version": label,
        "tools": [app_tool(tool)],
        "references": REFERENCES,
        "groups": [],
    }
    mine = None
    found = t.call("GET", "/apps", query={"search": cfg["name"], "limit": 100})
    for app in found.get("apps", []):
        if app.get("name") != cfg["name"]:
            continue
        if app.get("is_public"):
            print(f"  WARNING  an app named {cfg['name']!r} is PUBLIC ({app.get('id')}); "
                  "Oubliette apps are meant to stay private")
        elif app.get("permission") == "own" and mine is None:
            mine = app
    if mine is None:
        if dry:
            print(f"[dry-run] would POST /apps/de {json.dumps(body, indent=1)[:700]}")
            return body
        app = t.call("POST", "/apps/de", body)
        print(f"app created (private): {cfg['name']} {label} ({app['id']})  "
              f"https://de.cyverse.org/apps/de/{app['id']}")
        return app

    details = t.call("GET", f"/apps/de/{mine['id']}/details")
    labels = {mine.get("version"), details.get("version")}
    labels.update(v.get("version") for v in details.get("versions") or [] if isinstance(v, dict))
    labels.discard(None)
    if label in labels:
        print(f"app exists: {cfg['name']} ({mine['id']}), version {label} present")
        return mine
    shown = ", ".join(sorted(labels)) or "none reported"
    print(f"app exists: {cfg['name']} ({mine['id']}) with versions: {shown}")
    if tool["id"] == "DRY-RUN" or dry:
        print(f"[dry-run] would POST /apps/de/{mine['id']}/versions  version {label} on tool "
              f"{tool['name']} {tool['version']}")
        return mine
    app = t.call("POST", f"/apps/de/{mine['id']}/versions", body)
    print(f"app version added: {cfg['name']} {label} ({mine['id']})")
    return app or mine


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--agent", action="store_true", help="also create the agent tool + app (needs --admin)")
    ap.add_argument("--agent-only", action="store_true", help="only the agent tool + app (needs --admin)")
    ap.add_argument("--admin", action="store_true",
                    help="allow creating the agent tool through /admin/tools (DE admins). "
                         "A tool created there is PUBLIC at once. The user tool never uses it.")
    ap.add_argument("--dry-run", action="store_true", help="sign in and read, but write nothing")
    a = ap.parse_args()
    # keep stdout and the stderr warning in order when the output is piped to a log
    sys.stdout.reconfigure(line_buffering=True)
    variants = ["agent"] if a.agent_only else (["user", "agent"] if a.agent else ["user"])
    specs = {v: load_spec(v) for v in variants}
    # refuse before signing in, so a missing --admin never leaves half a registration
    for v in variants:
        why = admin_reasons(specs[v])
        if why and not a.admin:
            refuse_without_admin(specs[v], why)
    user = os.environ.get("VICE_INTEGRATOR_USERNAME")
    pw = os.environ.get("VICE_INTEGRATOR_PASSWORD")
    if not user or not pw:
        sys.exit("set VICE_INTEGRATOR_USERNAME and VICE_INTEGRATOR_PASSWORD in the environment")
    check_base_url()
    t = Terrain(user, pw)
    for v in variants:
        tool = ensure_tool(t, v, specs[v], a.dry_run, a.admin)
        ensure_app(t, v, tool, a.dry_run)
    print("\nThe apps are private. Grant access by sharing each app with a CyVerse team in the DE "
          "(Apps > Share); do not publish them.")
    if "agent" in variants:
        print("The agent TOOL is public: any DE user can build their own app on it. See oubliette/PLATFORM.md.")


if __name__ == "__main__":
    main()
