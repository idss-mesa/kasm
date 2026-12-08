#!/usr/bin/env python3
"""Create the GRIME AI DE tools and apps through the Terrain API.

    VICE_INTEGRATOR_USERNAME=... VICE_INTEGRATOR_PASSWORD=... python3 register.py [--gpu] [--dry-run]
    (--admin also needs DE_IMPLEMENTOR_EMAIL; DE_IMPLEMENTOR defaults to "CyVerse MESA")

Credentials come only from the environment (never argv). Idempotent: an existing
tool with the same name+version, or an app with the same name owned by you, is
reused, not duplicated. Apps are created private (unpublished); publish them in
the DE (Apps > ... > Make Public) once they have been tried.

  CPU: tool grime-ai-kasm 2.2.4.5          -> app "Grime AI Ubuntu Desktop"
  GPU: tool grime-ai-kasm-gpu 2.2.4.5-gpu  -> app "Grime AI Ubuntu Desktop (GPU)"
       (--gpu-only --admin: GPU requests, the /dev/shm device and 32 GiB memory
        need Terrain's /admin/tools API, i.e. a DE admin account. The
        "<name> (GPU)" app name is what the MESA Portal's link_app_variants
        looks for to offer CPU | GPU on one card.)
"""
import argparse
import base64
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("TERRAIN_URL", "https://de.cyverse.org/terrain")
HERE = os.path.dirname(os.path.abspath(__file__))

APPS = {
    "cpu": {
        "tool_file": "tool-cpu.json",
        "name": "Grime AI Ubuntu Desktop",
        "description": (
            "GRIME-AI 2.2.4.5 (GRIME Lab, https://github.com/GRIME-Lab/GRIME-AI) in a full Ubuntu 24.04 "
            "desktop in the browser (KasmVNC): acquire and organize ground-based time-lapse imagery "
            "(PhenoCam, NEON, USGS), extract ROI color/texture features, and segment with SAM2.1, "
            "YOLO11 and SegFormer (checkpoints pre-installed). CPU PyTorch. Launch GRIME-AI from the "
            "desktop icon or Applications > Science; save results under ~/data-store. Includes the "
            "MESA AI coding agents, MCP servers and CyVerse Data Store tools."
        ),
    },
    "gpu": {
        "tool_file": "tool-gpu.json",
        "name": "Grime AI Ubuntu Desktop (GPU)",
        "description": (
            "GRIME-AI 2.2.4.5 (GRIME Lab, https://github.com/GRIME-Lab/GRIME-AI) with CUDA PyTorch on one "
            "NVIDIA GPU, for SAM2.1 / YOLO11 / SegFormer training and inference on ground-based "
            "time-lapse imagery, in a full Ubuntu 24.04 desktop (KasmVNC, GPU OpenGL). Launch GRIME-AI "
            "from the desktop icon or Applications > Science; save results under ~/data-store. Includes "
            "the MESA AI coding agents, MCP servers, Ollama and CyVerse Data Store tools."
        ),
    },
}


class Terrain:
    def __init__(self, user, password):
        req = urllib.request.Request(BASE + "/token/keycloak")
        cred = base64.b64encode(f"{user}:{password}".encode()).decode()
        req.add_header("Authorization", "Basic " + cred)
        with urllib.request.urlopen(req, timeout=60) as r:
            self.token = json.load(r)["access_token"]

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


GPU_KEYS = ("min_gpus", "max_gpus", "gpu_models")


def dropped_fields(spec, got):
    """container fields of spec that Terrain did not store as requested"""
    bad = []
    for k, v in spec["container"].items():
        if k not in got or (not isinstance(v, (dict, list)) and got[k] != v):
            bad.append((k, v, got.get(k)))
    return bad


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


def ensure_tool(t, spec, dry, admin):
    """Find or create the tool. GPU tools go through /admin/tools: the user
    tools API rejects or drops GPU requests, /dev/shm devices and memory over
    16 GiB. A tool that exists but lost those fields is fixed in place (admin)."""
    gpu = any(k in spec["container"] for k in GPU_KEYS)
    tool = None
    found = t.call("GET", "/tools", query={"search": spec["name"], "limit": 100})
    for cand in found.get("tools", []):
        if cand.get("name") == spec["name"] and cand.get("version") == spec["version"]:
            tool = cand
            print(f"tool exists: {spec['name']} {spec['version']} ({tool['id']})")
            break
    if tool is None:
        if dry:
            if admin:
                admin_spec(spec)  # fail the dry run too if the email is missing
            print(f"[dry-run] would POST {'/admin/tools' if admin else '/tools'} {spec['name']} {spec['version']}")
            return {"id": "DRY-RUN", **spec}
        if admin:
            res = t.call("POST", "/admin/tools", {"tools": [admin_spec(spec)]})
            ids = res.get("tool_ids") or ([res["id"]] if "id" in res else [])
            if not ids:
                sys.exit(f"POST /admin/tools returned no tool id: {res}")
            tool = {"id": ids[0], **spec}
        else:
            tool = t.call("POST", "/tools", spec)
        print(f"tool created: {spec['name']} {spec['version']} ({tool['id']})")
    if dry:
        return tool
    got = t.call("GET", f"/tools/{tool['id']}").get("container", {})
    bad = dropped_fields(spec, got)
    if bad and admin:
        print(f"  fixing {len(bad)} container field(s) through PATCH /admin/tools/{tool['id']}")
        t.call("PATCH", f"/admin/tools/{tool['id']}", {k: v for k, v in spec.items() if k != "interactive"})
        got = t.call("GET", f"/tools/{tool['id']}").get("container", {})
        bad = dropped_fields(spec, got)
    for k, want, have in bad:
        print(f"  WARNING: container.{k} requested {want!r}, Terrain has {have!r}")
    if gpu and not (got.get("max_gpus") or 0) > 0:
        sys.exit(f"tool {tool['id']} has no GPU request (max_gpus={got.get('max_gpus')!r}); "
                 "not creating a CPU-only app under the GPU name. Re-run with --admin as a DE admin.")
    return tool


def ensure_app(t, variant, tool, dry):
    cfg = APPS[variant]
    found = t.call("GET", "/apps", query={"search": cfg["name"], "limit": 100})
    for app in found.get("apps", []):
        if app.get("name") == cfg["name"] and not app.get("is_public") and app.get("permission") == "own":
            print(f"app exists: {cfg['name']} ({app['id']})")
            return app
    body = {
        "name": cfg["name"],
        "description": cfg["description"],
        "version": tool["version"],
        "tools": [{
            "id": tool["id"], "name": tool["name"], "version": tool["version"],
            "type": "interactive", "interactive": True, "restricted": False,
        }],
        "references": ["https://github.com/GRIME-Lab/GRIME-AI", "https://gaugecam.org/grime-ai-details/"],
        "groups": [],
    }
    if dry:
        print(f"[dry-run] would POST /apps/de {json.dumps(body, indent=1)[:600]}")
        return body
    app = t.call("POST", "/apps/de", body)
    print(f"app created: {cfg['name']} ({app['id']})  https://de.cyverse.org/apps/de/{app['id']}")
    return app


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gpu", action="store_true", help="also create the GPU tool + app")
    ap.add_argument("--gpu-only", action="store_true", help="only the GPU tool + app")
    ap.add_argument("--admin", action="store_true", help="create/fix tools through /admin/tools (DE admins; required for GPU)")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    user = os.environ.get("VICE_INTEGRATOR_USERNAME")
    pw = os.environ.get("VICE_INTEGRATOR_PASSWORD")
    if not user or not pw:
        sys.exit("set VICE_INTEGRATOR_USERNAME and VICE_INTEGRATOR_PASSWORD in the environment")
    t = Terrain(user, pw)
    variants = ["gpu"] if a.gpu_only else (["cpu", "gpu"] if a.gpu else ["cpu"])
    for v in variants:
        with open(os.path.join(HERE, APPS[v]["tool_file"])) as f:
            spec = json.load(f)
        tool = ensure_tool(t, spec, a.dry_run, a.admin)
        ensure_app(t, v, tool, a.dry_run)


if __name__ == "__main__":
    main()
