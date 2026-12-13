# KASM Ubuntu Oubliette — a monitored, locked-down MESA KASM desktop for protected
# data, in a user variant (CPU) and an AI-agent variant (GPU, local model only).
platform = linux/amd64
version = 1.0.0
# image revision of this version: bump it for EVERY rebuild that is pushed (new
# base digest, any change). A pushed tag is never overwritten: `push` refuses, and
# the DE tool version is the full tag, so a rebuild is a new tool version.
image_rev ?= 2
repo = harbor.cyverse.org/vice/mesa-kasm-oubliette
kasm_repo = harbor.cyverse.org/vice/mesa-kasm

tag = $(version)-$(image_rev)
agent_tag = $(tag)-agent

# The MESA KASM images these layer on, pinned by digest so a tag identifies its
# base. `make base-digests` prints the current ones; change them here and bump
# image_rev.
base_user ?= $(kasm_repo)@sha256:d7befffd5af22af9790401c80707a4c87c100194dd8a9c5ca9e29576e15edc77
base_agent ?= $(kasm_repo)@sha256:df13840994f699312e407b9c88b84808562f40e60045e9fde916f982de3e1107

# seconds until a session resets
max_session ?= 28800
# agent variant: the model baked into the image and the digest it must have
# (an Ollama tag can move; the build fails when the digest differs and prints the
# one it pulled). The digest is the ID `ollama list` shows, in full.
model ?= qwen3.5:9b
model_digest ?= 56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90
# context window served by Ollama and written into the agents' settings
context_length ?= 65536

# ../sandbox/mesa-sandbox-lockdown.sh enters the build as a named context: it is
# shared by the idss-mesa repos and is not copied here
common_args = --build-context sandbox=../sandbox \
	--build-arg OUBLIETTE_VERSION="$(version)" --build-arg OUBLIETTE_MAX_SESSION="$(max_session)"

GPU ?= 0

pull-base:        ## fetch the pinned MESA KASM images
	docker pull "$(base_user)"
	docker pull "$(base_agent)"

base-digests:     ## current digests of mesa-kasm:latest and :gpu on Harbor
	@for t in latest gpu; do printf '%s: ' $$t; \
		docker buildx imagetools inspect "$(kasm_repo):$$t" --format '{{json .Manifest.Digest}}' | tr -d '"'; echo; done

build:            ## user variant, on mesa-kasm:latest
	docker buildx build --rm --platform "$(platform)" $(common_args) \
		--build-arg BASE_IMAGE="$(base_user)" --build-arg OUBLIETTE_VARIANT=user \
		--build-arg OUBLIETTE_TAG="$(tag)" -t "$(repo):$(tag)" --load .

build-agent:      ## agent variant, on mesa-kasm:gpu, with the model baked in
	docker buildx build --rm --platform "$(platform)" $(common_args) \
		--build-arg BASE_IMAGE="$(base_agent)" --build-arg OUBLIETTE_VARIANT=agent \
		--build-arg OUBLIETTE_TAG="$(agent_tag)" \
		--build-arg OLLAMA_MODEL="$(model)" --build-arg OLLAMA_MODEL_DIGEST="$(model_digest)" \
		--build-arg OLLAMA_CONTEXT_LENGTH="$(context_length)" \
		-t "$(repo):$(agent_tag)" --load .

test:             ## policy, audit and tamper tests on the user image (no GPU needed)
	./test-oubliette.sh "$(repo):$(tag)" user

test-agent:       ## the same plus the agent checks; GPU=<index> picks the device for the live prompts
	GPU=$(GPU) ./test-oubliette.sh "$(repo):$(agent_tag)" agent

# Refuse to overwrite: the tag a DE tool names must keep meaning the image that
# was tested. Only Harbor's own "not found" counts as a free tag; any other
# failure of the lookup (network, auth) stops the push.
define refuse_existing_tag
	@if msg=$$(docker buildx imagetools inspect "$(1)" 2>&1 >/dev/null); then \
		echo "$(1) is already on Harbor: bump image_rev" >&2; exit 1; \
	elif ! printf '%s' "$$msg" | grep -qi 'not found'; then \
		echo "cannot tell whether $(1) is on Harbor, not pushing: $$msg" >&2; exit 1; \
	fi
endef

push:
	$(call refuse_existing_tag,$(repo):$(tag))
	docker push "$(repo):$(tag)"

push-agent:
	$(call refuse_existing_tag,$(repo):$(agent_tag))
	docker push "$(repo):$(agent_tag)"

run:              ## loopback only: outside VICE the desktop has no authentication
	docker run --rm --shm-size=1g -p 127.0.0.1:6901:6901 -e IPLANT_USER=$$USER "$(repo):$(tag)"

run-agent:
	docker run --rm --gpus "device=$(GPU)" --shm-size=2g -p 127.0.0.1:6901:6901 -e IPLANT_USER=$$USER "$(repo):$(agent_tag)"

print-tag:        ## image references, for CI
	@echo "$(repo):$(tag)"

print-tag-agent:
	@echo "$(repo):$(agent_tag)"

print-base:       ## the pinned base of the user image, for CI
	@echo "$(base_user)"

print-max-session: ## the session limit baked into both images (seconds), for CI
	@echo "$(max_session)"

.PHONY: pull-base base-digests build build-agent test test-agent push push-agent run run-agent print-tag print-tag-agent print-base print-max-session
