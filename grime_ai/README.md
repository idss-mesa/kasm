# Grime AI Ubuntu Desktop — CyVerse VICE

[GRIME-AI](https://github.com/GRIME-Lab/GRIME-AI) **2.2.4.5** ([release](https://github.com/GRIME-Lab/GRIME-AI/releases/tag/v2.2.4.5), GRIME Lab, Apache-2.0) on the MESA KASM Ubuntu 24.04 desktop. GRIME-AI covers the data science workflow for ground-based time-lapse imagery: download from PhenoCam, NEON and USGS, organize images, extract ROI color and texture features, and segment with SAM2.1, YOLO11 and SegFormer.

| Image | Base | PyTorch |
| --- | --- | --- |
| `harbor.cyverse.org/vice/mesa-kasm-grime-ai:2.2.4.5-1` (also `:latest`) | `mesa-kasm:latest` | 2.8 CPU |
| `harbor.cyverse.org/vice/mesa-kasm-grime-ai:2.2.4.5-1-gpu` (also `:gpu`) | `mesa-kasm:gpu` | 2.8 CUDA 12.9 |

The versioned tag is `<GRIME-AI version>-<image revision>`: `2.2.4.5-1` is the first rebuild of 2.2.4.5 (on the base images that have the metrics beacon). The earlier `2.2.4.5` and `2.2.4.5-gpu` tags stay as they were pushed.

Both images keep everything from their base: the KasmVNC XFCE desktop on port 6901, the agent CLIs, the MESA MCP servers, the Data Store tools and the metrics beacon behind the MESA Portal's Usage charts (see [../README.md](../README.md)). On `:gpu` you also get GPU OpenGL, Ollama and `mesa-gpu-check`.

## What this layer adds

- `/opt/grimeai`: a conda env (micromamba 2.10, pinned and sha256-checked) with `grimelab::grime-ai=2.2.4.5`, Python 3.12 and the matching PyTorch build. GRIME-AI's own install route is this conda package.
- SAM2.1 checkpoints (tiny, small, base_plus, large; sha256-checked against Hugging Face by GRIME-AI's downloader) and YOLO11 n/s/m/l weights, baked in. GRIME-AI's segmentation tools do not run without them.
- [vice-app-integrator](https://github.com/tyson-swetnam/vice-app-integrator) (the VICE app builder MCP server, commit `c4947f3`) at `/usr/local/bin/vice-app-integrator`, set up in Claude Code, Codex, OpenCode and Antigravity next to the base's `irods`, `irods-auth` (Claude Code), `mesa`, `formation` and `filesystem` servers. VICE has no OS keychain, so run `vice-integrator-login` once per session: it checks your CyVerse login against Terrain and saves it to `~/.config/vice-app-integrator/env` (mode 600), which the `vice-app-integrator-mcp` wrapper reads. Without it the server does not start and tells you to run that command. Its Docker build/run tools need a Docker daemon, which VICE pods do not have.
- Agent instructions pointing to the MESA docs at <https://idss-mesa.github.io/docs/llms.txt>, plus GRIME-AI usage notes ([agents/MESA-AGENTS.md](agents/MESA-AGENTS.md)), installed as `~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`, `~/.config/opencode/AGENTS.md` and `~/.gemini/GEMINI.md`.
- Launchers `grime-ai` and `grime-ai-sage`, menu entries under *Applications > Science* (GRIME-AI, GRIME-AI with debugging, SAGE) and a desktop icon.

`/opt/grimeai` is not on `PATH`: its `python3` would shadow the system one that `vnc_startup.sh` needs. The launcher puts the env first only for GRIME-AI. It also sets the env's `lib` ahead of the Kasm base's `LD_LIBRARY_PATH` (otherwise Qt5 picks up system libraries), uses software Qt Quick, turns off QtWebEngine's Chromium sandbox (the pod has no user namespaces) and, on `:gpu`, sources the CUDA forward-compat env.

GRIME-AI keeps settings and outputs in `~/Documents/GRIME-AI`. In VICE the home directory is lost when the analysis ends, so save results under `~/data-store`.

## Build, test, push

```bash
cd kasm/grime_ai
make pull-base          # mesa-kasm:latest and :gpu from Harbor
make build test push    # CPU
make build-gpu test-gpu push-gpu   # GPU (needs an NVIDIA GPU for test-gpu; GPU=<index>)
```

vice-app-integrator is a private repo, so the build does not clone it: `make build`/`build-gpu` first run `make via-src`, which exports exactly commit `via_commit` (committed content only, no `.git`) from a local clone (`via_repo`, default `../../vice-app-integrator`) into `.build/` and passes it as the `via-src` build context. Bump `via_commit` in the Makefile and `VICE_APP_INTEGRATOR_COMMIT` in the Dockerfile together.

Image sizes (uncompressed): CPU 23.7 GB (`mesa-kasm:latest` is 17 GB), GPU 43.9 GB (`mesa-kasm:gpu` is 27.8 GB). Most of the GPU difference is the CUDA PyTorch stack in `/opt/grimeai`; conda-forge has no CUDA 12.6 build of PyTorch 2.8, only 12.9, which runs on R535 hosts through the base's probe-gated cuda-compat (tested on a T4 with driver 535).

`test-grime-ai.sh` checks the version, the baked weights, launchers, file ownership, the MCP setup for every agent, the docs instructions and a vice-app-integrator MCP `tools/list` handshake (T1), loads the SAM2.1 tiny checkpoint and runs one prediction (T2, on CUDA for `gpu`), then starts the desktop as VICE does and confirms the GRIME-AI main window is still up after 60 s (T3). The `2.2.4.5` and `2.2.4.5-gpu` images passed on gpu06 on 2026-12-08 (GPU: Tesla T4, driver 535).

T3 also checks the metrics beacon (added after that run): `MESA_METRICS` lines on the container log and exactly one beacon process, as uid 1000. Nothing in `grime_ai/` starts the beacon. It comes with the base's `vnc_startup.sh`, so build on base images that have it.

To move to a new GRIME-AI release, change `grime_version` in the Makefile, the `GRIME_VERSION` default in the Dockerfile, and the versions in `de/`, and set `image_rev` back to 1. The base images are unpinned (`mesa-kasm:latest` / `:gpu`); `make pull-base` before each build.

To rebuild the same GRIME-AI release (for example on new base images), bump `image_rev` in the Makefile and `image.tag` in `de/tool-cpu.json` / `de/tool-gpu.json`. `make build`, `test` and `push` all use `<grime_version>-<image_rev>` (GPU: `-gpu` appended), so after the bump the earlier versioned tags are left alone. Nothing here or on Harbor stops a second push of the same tag: before `make push`, check that the new tag is not on Harbor yet (`docker manifest inspect <image>:<tag>`). `:latest` and `:gpu` move with every push. Then change only the image tag of the two existing DE tools (DE admin; do not re-run `de/register.py` for a tag change).

## DE tools and apps

| | CPU | GPU |
| --- | --- | --- |
| DE app | **Grime AI Ubuntu Desktop** | **Grime AI Ubuntu Desktop (GPU)** |
| Tool (name / version) | `grime-ai-kasm` / `2.2.4.5` | `grime-ai-kasm-gpu` / `2.2.4.5-gpu` |
| Spec | [de/tool-cpu.json](de/tool-cpu.json) | [de/tool-gpu.json](de/tool-gpu.json) |
| Image tag | `2.2.4.5-1` | `2.2.4.5-1-gpu` |
| Resources | up to 32 cores, 8–128 GiB | 4–32 cores, 16–128 GiB, 1–4 × NVIDIA A16, 2 GiB `/dev/shm` |

Both: interactive, `bridge` network, cas-proxy, port 6901, UID 1000, working directory `/home/kasm-user/data-store`, skip `/tmp` mount.

[de/register.py](de/register.py) creates the tool and the (private) app through the Terrain API. It reads credentials only from the environment and reuses a tool or app that already exists:

```bash
export VICE_INTEGRATOR_USERNAME=<cyverse-user>
read -rs VICE_INTEGRATOR_PASSWORD && export VICE_INTEGRATOR_PASSWORD
python3 de/register.py            # CPU tool + app (add --admin: its 128 GiB limit is above the user API's 16 GiB cap)
python3 de/register.py --gpu-only --admin   # GPU tool + app (DE admin account)
```

The user tools API (`/tools`) caps memory at 16 GiB and drops or rejects GPU requests and the `/dev/shm` device. So the GPU tool is created, or an existing CPU-only copy of it fixed, through `/admin/tools` (`--admin`, needs a DE admin account). Without `--admin`, the script stops before creating a GPU app whose tool has no GPU. The GPU app's name, `<CPU app name> (GPU)`, is what the MESA Portal's `link_app_variants` looks for: after both apps are public, run `import_de_apps` and `link_app_variants` in mesa-portal to show one card with a CPU | GPU choice. Publish (make public) an app in the DE after trying it.
