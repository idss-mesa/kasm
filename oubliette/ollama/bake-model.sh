#!/usr/bin/env bash
# bake-model.sh — bake one Ollama model into the Oubliette agent image.
#
#   bake-model.sh <model:tag> <expected sha256 digest, 64 hex>
#
# Build-time only, as root, in ONE Dockerfile RUN step (a later chown/chmod of
# the store would copy ~7 GB into a second layer). Not shipped in the image:
#
#   RUN --mount=type=bind,source=ollama/bake-model.sh,target=/tmp/bake-model.sh \
#       bash /tmp/bake-model.sh "${OLLAMA_MODEL}" "${OLLAMA_MODEL_DIGEST}"
#
# What it does:
#   1. starts a private `ollama serve` on loopback with a throwaway HOME (so no
#      root-owned ~/.ollama lands in /home/kasm-user) and
#      OLLAMA_MODELS=/opt/ollama/models (the final path: manifest links are
#      relative to it);
#   2. pulls the model and compares its digest with the expected one;
#   3. re-hashes every blob the manifest names, and refuses a model that needs
#      a writable store at load time (split GGUF shards);
#   4. stops the server, leaves the store root-owned and not writable by
#      anyone else, writes /opt/ollama/baked-model, removes the throwaway HOME;
#   5. proves that uid 1000 can serve and list the model from that store.
#
# The digest to pin is the one `ollama list` shows as ID (first 12 hex) and
# /api/tags reports in full: the sha256 of the registry manifest Ollama selected
# for this platform (runner llamacpp, format gguf). It names the weights,
# projector, template, parameters and license by their own sha256, so it changes
# exactly when what runs changes. It is NOT the sha256 of what the tag points
# to (manifests-v2/<host>/<ns>/<model>/<tag>): for qwen3.5:9b that is a manifest
# list which also covers a variant this image never loads (MLX); it is written
# to the record as tag_digest for information, and equals the digest for tags
# that are a single manifest. It is NOT the sha256 of the file under manifests/
# either, which Ollama writes locally in its older layout. An Ollama tag is
# mutable: when the digest moves, review the model and update
# OLLAMA_MODEL_DIGEST in the Makefile.
set -euo pipefail
umask 022

STORE=/opt/ollama/models          # fixed by the image contract (ENV OLLAMA_MODELS)
RECORD=/opt/ollama/baked-model    # read by mesa-gpu-check and the MOTD panel
RUNTIME_UID=1000                  # kasm-user
BAKE_HOST=127.0.0.1:11434
PULL_ATTEMPTS=3

die() { echo "bake-model: ERROR: $*" >&2; exit 1; }
say() { echo "bake-model: $*"; }

[ $# -eq 2 ] || die "usage: bake-model.sh <model:tag> <expected sha256 digest>"
model=$1
expected=${2#sha256:}
expected=${expected,,}
[ "$(id -u)" = 0 ] || die "must run as root (the store has to be root-owned)"
case "$model" in
    *:*) ;;
    *) die "model '$model' has no tag; name the tag explicitly (e.g. qwen3.5:9b)" ;;
esac
[[ $expected =~ ^[0-9a-f]{64}$ ]] \
    || die "expected digest must be 64 hex characters (optionally prefixed sha256:), got '$2'"
for tool in ollama python3 setpriv sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool not found"
done

build_home=$(mktemp -d /tmp/ollama-bake.XXXXXX)
server_pid=
stop_server() {
    [ -n "$server_pid" ] || return 0
    kill -TERM "$server_pid" 2>/dev/null || true
    for _ in $(seq 1 60); do
        kill -0 "$server_pid" 2>/dev/null || break
        sleep 0.5
    done
    if kill -0 "$server_pid" 2>/dev/null; then
        kill -KILL "$server_pid" 2>/dev/null || true
        echo "bake-model: WARNING: ollama serve (pid $server_pid) ignored SIGTERM and was killed" >&2
    fi
    wait "$server_pid" 2>/dev/null || true
    server_pid=
}
cleanup() {
    stop_server
    rm -rf "$build_home"
}
trap cleanup EXIT

# start_server <uid> <home> <log>: a private server on loopback. The Ollama
# environment is rebuilt from nothing so the result does not depend on where in
# the Dockerfile ENV is set. OLLAMA_NO_CLOUD=1 does not stop a registry pull.
start_server() {
    local uid=$1 home=$2 log=$3
    setpriv --reuid "$uid" --regid "$uid" --clear-groups \
        env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        HOME="$home" OLLAMA_HOST="$BAKE_HOST" OLLAMA_MODELS="$STORE" \
        OLLAMA_NOPRUNE=1 OLLAMA_NO_CLOUD=1 \
        ollama serve >"$log" 2>&1 &
    server_pid=$!
    for _ in $(seq 1 120); do
        kill -0 "$server_pid" 2>/dev/null || break
        if ollama list >/dev/null 2>&1; then
            # setpriv, env and the ollama wrapper all exec, so this is the server
            [ "$(stat -c %u "/proc/$server_pid" 2>/dev/null)" = "$uid" ] && return 0
            echo "bake-model: ollama serve (pid $server_pid) is not running as uid $uid" >&2
            return 1
        fi
        sleep 0.5
    done
    echo "bake-model: ollama serve (uid $uid) did not answer on $BAKE_HOST; its log:" >&2
    tail -n 30 "$log" >&2 || true
    return 1
}

export HOME=$build_home OLLAMA_HOST=$BAKE_HOST OLLAMA_MODELS=$STORE
if ollama list >/dev/null 2>&1; then
    die "an Ollama server already answers on $BAKE_HOST; refusing to bake through a server this script did not start"
fi

mkdir -p "$STORE"
say "ollama $(ollama --version 2>/dev/null | awk 'END {print $NF}'): pulling $model into $STORE"
start_server 0 "$build_home" "$build_home/serve.log" || die "could not start ollama serve as root"

# `ollama pull` redraws a progress bar with escape codes even without a TTY, so
# its output goes to a file and the build log gets a size line every 30 s.
pulled=0
for attempt in $(seq 1 "$PULL_ATTEMPTS"); do
    ollama pull "$model" >"$build_home/pull.log" 2>&1 &
    pull_pid=$!
    ticks=0
    while kill -0 "$pull_pid" 2>/dev/null; do
        sleep 1
        ticks=$((ticks + 1))
        if [ $((ticks % 30)) -eq 0 ]; then
            say "  ... $(du -sh "$STORE" 2>/dev/null | cut -f1) on disk after ${ticks}s"
        fi
    done
    if wait "$pull_pid"; then
        pulled=1
        break
    fi
    echo "bake-model: pull attempt $attempt/$PULL_ATTEMPTS failed:" >&2
    tr '\r' '\n' <"$build_home/pull.log" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | grep -v '^[[:space:]]*$' | tail -n 5 >&2 || true
    sleep 5
done
[ "$pulled" = 1 ] || die "ollama pull $model failed $PULL_ATTEMPTS times (network? model name?)"

# Fill Ollama's GGUF metadata cache ($STORE/metadata) while the store is still
# writable, and put the model card in the build log.
ollama show "$model" || die "ollama show $model failed after a successful pull"

# verify <phase>: ask the running server which manifest it selected for the
# model and check it against the expected digest. In phase "bake" it also
# re-hashes the blobs and applies the read-only-store rules.
verify() {
    python3 -I - "$1" "$STORE" "$model" "$expected" "$BAKE_HOST" "$RECORD" "$RUNTIME_UID" <<'PY'
import hashlib
import json
import os
import sys
import urllib.request

phase, store, model, expected, host, record, runtime_uid = sys.argv[1:8]
MODEL = "application/vnd.ollama.image.model"
DRAFT = "application/vnd.ollama.image.draft"
MANIFEST_LIST = "application/vnd.ollama.manifest.list.v2+json"


def die(msg):
    print(f"bake-model: ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def blob(digest):
    return os.path.join(store, "blobs", "sha256-" + digest.removeprefix("sha256:"))


opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))  # loopback, never a proxy
with opener.open(f"http://{host}/api/tags", timeout=30) as r:
    models = json.load(r).get("models") or []
names = [m.get("name") for m in models]
if len(models) != 1:
    die(f"the store must hold exactly one model, found {len(models)}: {names}")
entry = models[0]
if entry.get("name") != model:
    die(f"the store lists the model as '{entry.get('name')}', not '{model}'; pass the name exactly as `ollama list` prints it")
actual = (entry.get("digest") or "").removeprefix("sha256:")
if actual != expected:
    die(
        f"digest mismatch for {model}\n"
        f"    expected sha256:{expected}\n"
        f"    pulled   sha256:{actual}\n"
        "  The registry tag moved (or the pin is wrong). Review the model, then update OLLAMA_MODEL_DIGEST."
    )
if phase != "bake":
    print(f"bake-model: ollama serve as uid {runtime_uid} lists {model} sha256:{actual[:12]} from the finished store")
    sys.exit(0)

# The digest is the sha256 of the manifest blob: check it without trusting the server.
mpath = blob(actual)
if not os.path.isfile(mpath):
    die(f"manifest blob {mpath} is missing (unexpected store layout for this Ollama version)")
if sha256_of(mpath) != actual:
    die(f"manifest blob {mpath} does not hash to its name")
with open(mpath, "rb") as f:
    manifest = json.load(f)
if manifest.get("mediaType") == MANIFEST_LIST:
    die("the selected manifest is a manifest list; expected a runnable manifest")

layers = list(manifest.get("layers") or [])
config = manifest.get("config") or {}
total = 0
for layer in ([config] if config.get("digest") else []) + layers:
    path = blob(layer["digest"])
    if not os.path.isfile(path):
        die(f"blob {layer['digest']} ({layer.get('mediaType')}) is missing from the store")
    size = os.path.getsize(path)
    if "size" in layer and size != layer["size"]:
        die(f"blob {layer['digest']} is {size} bytes, the manifest says {layer['size']}")
    if sha256_of(path) != layer["digest"].removeprefix("sha256:"):
        die(f"blob {layer['digest']} does not hash to its name")
    total += size

# Ollama loads a split GGUF (more than one model or draft layer) by creating a
# temporary directory of hard links inside blobs/. The baked store is read-only
# for the session user, so such a model would pull fine and never load.
n_model = sum(1 for layer in layers if layer.get("mediaType") == MODEL)
n_draft = sum(1 for layer in layers if layer.get("mediaType") == DRAFT)
if n_model != 1 or n_draft > 1:
    die(
        f"{model} has {n_model} model layer(s) and {n_draft} draft layer(s): a split GGUF needs a writable "
        "model store at load time and cannot be served from the read-only baked store. Pick a single-file model."
    )
fmt = manifest.get("format") or (entry.get("details") or {}).get("format") or "unknown"
if fmt != "gguf":
    print(f"bake-model: WARNING: {model} is format '{fmt}', not gguf; only gguf was tested on a read-only store", file=sys.stderr)

tag_digest = ""
for root, _dirs, files in os.walk(os.path.join(store, "manifests-v2")):
    for name in files:
        tag_digest = sha256_of(os.path.join(root, name))

with open(record, "w") as f:
    f.write(f"model={model}\n")
    f.write(f"digest=sha256:{actual}\n")
    f.write(f"tag_digest={'sha256:' + tag_digest if tag_digest else ''}\n")
    f.write(f"format={fmt}\n")
    f.write(f"bytes={total}\n")
print(f"bake-model: {model} sha256:{actual} verified: {len(layers)} layers, {total / 1e9:.2f} GB, format {fmt}")
PY
}

verify bake
stop_server

# Leave nothing behind that marks an unfinished or writable store.
partials=$(find "$STORE" \( -name '*-partial*' -o -name '.ollama-split-*' \) -print | head -n 5)
[ -z "$partials" ] || die "unfinished downloads left in the store: $partials"
# Ollama exits at startup if a manifest root is missing and cannot be created.
mkdir -p "$STORE/blobs" "$STORE/manifests" "$STORE/manifests-v2"
chown -R 0:0 /opt/ollama
# Ollama writes its metadata cache 0600 (root only): open it to the session user.
chmod -R a+rX,go-w /opt/ollama
loose=$(find /opt/ollama ! -type l \( ! -uid 0 -o ! -gid 0 -o -perm /022 \) -print | head -n 5)
[ -z "$loose" ] || die "store entries not root-owned or writable by others: $loose"

# The runtime user must be able to serve from this store without writing to it.
# This is the failure the image would otherwise only show at session start,
# silently: mesa-gpu-entrypoint discards the server's output.
check_home=$(mktemp -d /tmp/ollama-bake-check.XXXXXX)
chown "$RUNTIME_UID:$RUNTIME_UID" "$check_home"
if ! start_server "$RUNTIME_UID" "$check_home" "$check_home/serve.log"; then
    rm -rf "$check_home"
    die "uid $RUNTIME_UID cannot run ollama serve on the finished store"
fi
verify check || { rm -rf "$check_home"; exit 1; }
stop_server
rm -rf "$check_home"

changed=$(find /opt/ollama ! -type l \( ! -uid 0 -o -perm /022 \) -print | head -n 5)
[ -z "$changed" ] || die "serving as uid $RUNTIME_UID changed the store: $changed"

say "done: $(du -sh "$STORE" | cut -f1) in $STORE, record in $RECORD"
cat "$RECORD"
