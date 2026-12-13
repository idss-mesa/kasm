# Local model (agent variant): notes for the lead

Not shipped in the image. Everything below was run on this host on 2026-12-12 in
throwaway containers of `harbor.cyverse.org/vice/mesa-kasm:gpu` (Ollama 0.40.11,
host driver 535.216.03, one Tesla T4 via `--gpus device=2`), unless marked
"not checked".

## Files

| File | Installed as | When |
|---|---|---|
| `bake-model.sh` | not installed (bind-mounted into one `RUN`) | build, root |
| `mesa-ollama-start.sh` | `/usr/local/bin/mesa-ollama-start` (replaces the base's) | run time, uid 1000 |
| `mesa-gpu-check.sh` | `/usr/local/bin/mesa-gpu-check` (replaces the base's) | run time, uid 1000 |
| `motd-gpu.sh` | `/etc/mesa/motd-gpu.sh` (replaces the base's) | run time, uid 1000 |

`bake-model.sh` also writes `/opt/ollama/baked-model` (root, 0644; `model=`,
`digest=`, `tag_digest=`, `format=`, `bytes=`). The check and the MOTD panel read
the model name from it and fall back to `$OUBLIETTE_MODEL`.

## Dockerfile (agent variant only)

```dockerfile
ARG OLLAMA_MODEL=qwen3.5:9b
ARG OLLAMA_MODEL_DIGEST=56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90

# Before the script and config layers, so editing them does not re-pull 6.5 GB.
# One RUN: pull, verify, chown/chmod and the uid-1000 serve check all happen here.
USER root
RUN --mount=type=bind,source=ollama/bake-model.sh,target=/tmp/bake-model.sh \
    bash /tmp/bake-model.sh "${OLLAMA_MODEL}" "${OLLAMA_MODEL_DIGEST}"

ENV OLLAMA_HOST=127.0.0.1:11434 OLLAMA_MODELS=/opt/ollama/models \
    OLLAMA_NOPRUNE=1 OLLAMA_NO_CLOUD=1 OLLAMA_CONTEXT_LENGTH=65536 \
    OUBLIETTE_MODEL=${OLLAMA_MODEL}

COPY --chmod=755 ollama/mesa-ollama-start.sh /usr/local/bin/mesa-ollama-start
COPY --chmod=755 ollama/mesa-gpu-check.sh    /usr/local/bin/mesa-gpu-check
COPY --chmod=755 ollama/motd-gpu.sh          /etc/mesa/motd-gpu.sh
RUN rm -f /usr/local/bin/ollama-setup
```

- The bake needs network at build time (registry.ollama.ai and its blob host)
  and `python3`, `setpriv`, `sha256sum` (all in the base). It took 43 s here.
- It does not depend on `ENV` order: it sets `HOME`, `OLLAMA_HOST` and
  `OLLAMA_MODELS` itself and starts its server under `env -i`.
- It refuses to run if a server already answers on 127.0.0.1:11434.
- `motd-oubliette.sh` should run `/etc/mesa/motd-gpu.sh` when it is executable
  (the panel prints GPU, DRIVER, MODEL, OLLAMA and the diagnostics line).
- `mesa-gpu-check.desktop` can stay: the replacement pulls nothing.
- Makefile: `OLLAMA_MODEL` and `OLLAMA_MODEL_DIGEST` as variables passed with
  `--build-arg`. To pin a new model, build once with a wrong 64-hex digest; the
  error prints the pulled one.
- The session environment (after the startup script's `env -i`) should keep
  `OLLAMA_HOST`, `OLLAMA_MODELS`, `OLLAMA_NOPRUNE`, `OLLAMA_NO_CLOUD`, so a user
  who restarts `ollama serve` by hand gets the same policy. `mesa-ollama-start`
  does not need them: it pins its own.
- The base `:gpu` image already has five root-owned entries under
  `/home/kasm-user` (`.conda`, `.conda/environments.txt`, `.cache/conda`, ...).
  A final `find /home/kasm-user -xdev ! -uid 1000` assertion fails on them
  unless the Dockerfile chowns or removes them. The bake adds none.

## What was measured

**Digest to pin.** `56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90`:
the `ID` of `ollama list` (first 12 hex), the `digest` of `/api/tags` in full,
and the sha256 of `blobs/sha256-56671c…` (checked with `sha256sum`). It is the
manifest of the runnable variant (`runner: llamacpp`, `format: gguf`) and names
the five layers by sha256. Not pinned: `fdf5fd4c…7b01`, the sha256 of what the
tag points to (`manifests-v2/ollama.com/library/qwen3.5/9b`), a manifest list
with a second, MLX child; and `85879493…ca49`, the file under
`manifests/registry.ollama.ai/…`, which Ollama writes locally. For a tag that is
a single manifest (`qwen3:0.6b`) the first two are the same value.

**Root-owned store, uid 1000.** `ollama serve` as uid 1000 lists and runs the
model from the root-owned, 0755/0644 store with `OLLAMA_NOPRUNE=1`. Without it
the server also starts on this exact store; with one empty directory under
`manifests/` it exits 1 with
`Error: remove /opt/ollama/models/manifests/empty-dir: permission denied`.
If `manifests/` is missing, the server stays up but `ollama list` fails with
`Error: mkdir /opt/ollama/models/manifests: permission denied: ensure path elements are traversable`
(with or without `OLLAMA_NOPRUNE`), which is why the bake creates both roots.

**Pull on that store.** `ollama pull qwen3:0.6b` exits 1 with
`Error: open /opt/ollama/models/blobs/sha256-7f4030143c1c477224c5434f8272c662a8b042079a0a584f0a27a1684fe2e1fa-partial-0: permission denied`
(`POST /api/pull` returns 500 with the same text). `ollama rm`, `ollama cp` and
`ollama create` also fail with `permission denied` / `operation not permitted`.
A test should match `permission denied`, not the blob name.

**`OLLAMA_NO_CLOUD=1`.** Server log: `msg="Ollama cloud disabled: true"`.
`gpt-oss:120b-cloud` and `qwen3-coder:cloud` on `/v1/messages`,
`/v1/chat/completions`, `/v1/responses` and `/api/chat` all return HTTP 403
`{"error":"ollama cloud is disabled: remote model is unavailable"}`;
`/api/experimental/web_search` returns 403
`{"error":"ollama cloud is disabled: web search is unavailable"}`. A second
server started without the flag logged `disabled: false` and tried to forward
the same request to `https://ollama.com:443/v1/messages`. `ollama signin` still
prints a connect URL with the flag set. `OLLAMA_NO_CLOUD=1` does not stop
`ollama pull` from the registry (the bake runs with it).

**Placement on one T4 (15360 MiB), `q8_0` KV cache, flash attention.**

| `OLLAMA_CONTEXT_LENGTH` | `ollama ps` | size | GPU memory used |
|---|---|---|---|
| 32768 | 100% GPU | 6.3 GB | 6989 MiB |
| 65536 | 100% GPU | 6.9 GB | 7589 MiB |
| 131072 | 100% GPU | 8.4 GB | 9005 MiB |

Recommendation: **65536**. A 50,489-token prompt at 65536 was evaluated in 61 s
and answered, with 7605 MiB in use. 131072 also fits, but a full window would
take minutes to read on a T4. The first load in a fresh container took 91 to
94 s in three runs (later loads 4.3 s; `~/.nv` held 74 MB afterwards; cause not
isolated), so the first agent prompt of every session waits about that long:
give GPU tests and hook timeouts room for it.

**Endpoints.** `/v1/messages` (Anthropic; text and a `tool_use` block),
`/v1/responses`, `/v1/chat/completions` and `/v1/models` answer 200 for the
baked model. `/v1/messages/count_tokens` is 404. An unknown model id
(`claude-haiku-4-5`) on `/v1/messages` is 404 `not_found_error`, so every model
the agents ask for must be mapped to the baked one.

## Limits

- `mesa-ollama-start` fixes the environment of the server it starts. The
  session user can stop it and start another with any environment or store.
  The MOTD and `mesa-gpu-check` report what answers on 127.0.0.1:11434.
  `mesa-gpu-check` reads the cloud state from the newest `/tmp/ollama-*.log`
  (it reports FAIL on `cloud disabled: false`), so it only sees servers that
  log there; it is a diagnostic, not a control.
- Not checked: an A16 or any GPU other than the T4; a real split-GGUF model
  (the refusal was exercised with a stub store only); non-GGUF models (the
  bake warns); the scripts inside the built Oubliette image.
