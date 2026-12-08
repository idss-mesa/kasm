# MESA Grime AI Ubuntu Desktop — agent notes

You are running inside the **Grime AI Ubuntu Desktop**, a CyVerse VICE app: an Ubuntu 24.04 XFCE desktop (KasmVNC) as user `kasm-user`, with GRIME-AI installed.

## Documentation

MESA documentation is indexed for agents at **https://idss-mesa.github.io/docs/llms.txt** (the whole corpus in one file: https://idss-mesa.github.io/docs/llms-full.txt). Read it before answering questions about the MESA Portal, the MESA apps, the MCP servers, CyVerse credentials or troubleshooting. If `*.github.io` is blocked, the raw sources are at `https://raw.githubusercontent.com/idss-mesa/docs/main/docs/<path>.md`.

GRIME-AI: https://github.com/GRIME-Lab/GRIME-AI (version in this image: 2.2.4.5).

## MCP servers registered here

| Server | What it does | Needs |
| --- | --- | --- |
| `irods` (+ `irods-auth` in Claude Code) | CyVerse Data Store (iRODS) | public data: nothing; your data: `cyverse-login` (local server) or `claude mcp login irods-auth` |
| `mesa` | mesa-mcp: Data Store, ontology AVUs, DataCite, DuckLake metadata history | `cyverse-login` |
| `formation` | CyVerse's hosted Formation server (https://de.cyverse.org/formation/mcp): launch DE apps, manage analyses | browser sign-in on first use |
| `vice-app-integrator` | Build VICE apps: Dockerfile generation and validation, DE tool/app create/update/publish, registry and GitHub tools | `vice-integrator-login` (no OS keychain in VICE) |
| `filesystem` | files under `~/Desktop` and `~/data-store` | nothing |

`vice-app-integrator`'s Docker build/run tools need a Docker daemon, which a VICE pod does not have; use them on a workstation.

## GRIME-AI in this image

- Launch: `grime-ai` (GUI), `grime-ai-sage` (SAGE annotator); menu *Applications > Science*.
- Python env: `/opt/grimeai` (Python 3.12, PyTorch 2.8, sam2, ultralytics, transformers). Run scripts with `/opt/grimeai/bin/python` or `micromamba run -p /opt/grimeai ...`. Do not add `/opt/grimeai/bin` to `PATH` in `~/.bashrc`: the desktop's startup needs the system `python3`.
- SAM2.1 checkpoints are in the `sam2` package's `checkpoints/` dir; YOLO11 weights in `ultralytics/assets/`.
- GRIME-AI settings and outputs: `~/Documents/GRIME-AI`. The home directory is discarded when the analysis ends; keep results in `~/data-store` (the user's Data Store).
- On the GPU image, check the GPU with `mesa-gpu-check`; `torch.cuda.is_available()` works in `/opt/grimeai` after sourcing `/etc/profile.d/mesa-gpu-env.sh` (the `grime-ai` launcher does this).
