# GRIME AI Ubuntu Desktop — GRIME-AI on the MESA KASM desktop (CPU and NVIDIA GPU)
platform = linux/amd64
grime_version = 2.2.4.5
# image revision of this GRIME-AI version: bump it for every rebuild that is pushed
# (e.g. on a new base image). Never overwrite a pushed versioned tag: nothing here or
# on Harbor stops it, so check first with `docker manifest inspect <image>:<tag>`.
image_rev ?= 1
repo = harbor.cyverse.org/vice/mesa-kasm-grime-ai
kasm_repo = harbor.cyverse.org/vice/mesa-kasm

cpu_tags = -t "$(repo):$(grime_version)-$(image_rev)" -t "$(repo):latest"
gpu_tags = -t "$(repo):$(grime_version)-$(image_rev)-gpu" -t "$(repo):gpu"

# vice-app-integrator is a private repo: its source enters the build as the
# `via-src` context, a git-archive export of exactly via_commit from a local clone
via_repo ?= ../../vice-app-integrator
via_commit = c4947f3ad338aad10955586ff9472720cc814638
via_dir = .build/vice-app-integrator
via_args = --build-context via-src=$(via_dir) --build-arg VICE_APP_INTEGRATOR_COMMIT=$(via_commit)

pull-base:        ## fetch the published MESA KASM images these layer on
	docker pull "$(kasm_repo):latest"
	docker pull "$(kasm_repo):gpu"

via-src:          ## export vice-app-integrator@via_commit (committed content only) into .build/
	git -C "$(via_repo)" cat-file -e "$(via_commit)^{commit}"
	rm -rf "$(via_dir)" && mkdir -p "$(via_dir)"
	git -C "$(via_repo)" archive "$(via_commit)" | tar -x -C "$(via_dir)"
	echo "$(via_commit)" > "$(via_dir)/VIA_COMMIT"

build: via-src    ## CPU image (CPU PyTorch) on mesa-kasm:latest
	docker buildx build --rm --platform "$(platform)" --build-arg BASE_IMAGE="$(kasm_repo):latest" \
		--build-arg GRIME_VERSION="$(grime_version)" --build-arg PYTORCH_SPEC='pytorch=2.8.*=cpu*' \
		$(via_args) $(cpu_tags) --load .

build-gpu: via-src ## GPU image (CUDA 12.9 PyTorch) on mesa-kasm:gpu
	docker buildx build --rm --platform "$(platform)" --build-arg BASE_IMAGE="$(kasm_repo):gpu" \
		--build-arg GRIME_VERSION="$(grime_version)" --build-arg PYTORCH_SPEC='pytorch=2.8.*=cuda129*' \
		--build-arg CONDA_OVERRIDE_CUDA=12.9 \
		$(via_args) $(gpu_tags) --load .

test:             ## smoke test the CPU image (no GPU needed)
	./test-grime-ai.sh "$(repo):$(grime_version)-$(image_rev)"

test-gpu:         ## smoke test the GPU image (NVIDIA GPU + nvidia-container-toolkit; GPU=<index>)
	./test-grime-ai.sh "$(repo):$(grime_version)-$(image_rev)-gpu" gpu

push:
	docker push "$(repo):$(grime_version)-$(image_rev)"
	docker push "$(repo):latest"

push-gpu:
	docker push "$(repo):$(grime_version)-$(image_rev)-gpu"
	docker push "$(repo):gpu"

run:              ## loopback only: outside VICE the desktop is unauthenticated
	docker run --rm --shm-size=1g -p 127.0.0.1:6901:6901 -e IPLANT_USER=$$USER "$(repo):latest"

run-gpu:
	docker run --rm --gpus all --shm-size=2g -p 127.0.0.1:6901:6901 -e IPLANT_USER=$$USER "$(repo):gpu"

.PHONY: via-src pull-base build build-gpu test test-gpu push push-gpu run run-gpu
