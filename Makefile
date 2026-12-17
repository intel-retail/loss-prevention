# Copyright © 2025 Intel Corporation. All rights reserved.
# SPDX-License-Identifier: Apache-2.0

.PHONY: update-submodules download-models download-samples download-sample-videos build-assets-downloader run-assets-downloader build-pipeline-runner run-loss-prevention run-lp down-lp clean-images clean-containers clean-all clean-project-images validate-config validate-camera-config validate-all-configs check-models check-device-env validate-display
-include .env


HTTP_PROXY := $(or $(HTTP_PROXY),$(http_proxy))
HTTPS_PROXY := $(or $(HTTPS_PROXY),$(https_proxy))
HOST_IP := $(shell ip route get 1.1.1.1 2>/dev/null | sed -n 's/.*src \([0-9.]*\).*/\1/p')
export HTTP_PROXY
export HTTPS_PROXY
PWD ?= $(shell pwd)
export PWD
LP_TAG ?= $(shell cat VERSION)
export LP_TAG
VLM_DEVICE ?= CPU
export VLM_DEVICE
TARGET_DEVICE ?= GPU
VLM_SERVICE_PORT ?= 8000
export VLM_SERVICE_PORT
LP_BASE_DIR ?= $(PWD)
export LP_BASE_DIR
LLM_BASE_DIR ?= $(PWD)/models/ovms-model
export LLM_BASE_DIR
MINIO_API_HOST_PORT ?= 4000
export MINIO_API_HOST_PORT
MINIO_CONSOLE_HOST_PORT ?= 4001
export MINIO_CONSOLE_HOST_PORT
LP_IP ?= $(HOST_IP)
export LP_IP
LOCAL_UID ?= $(shell id -u)
export LOCAL_UID
LOCAL_GID ?= $(shell id -g)
export LOCAL_GID
VIDEO_GROUP_ID ?= $(shell getent group video 2>/dev/null | cut -d: -f3 || echo 44)
export VIDEO_GROUP_ID
RENDER_GROUP_ID ?= $(shell getent group render 2>/dev/null | cut -d: -f3 || echo 1002)
export RENDER_GROUP_ID
USER_GROUP_ID ?= $(shell id -g)
export USER_GROUP_ID
# Default values for benchmark
PIPELINE_COUNT ?= 1
ROUND_ROBIN_COUNT ?= 128
export ROUND_ROBIN_COUNT
INIT_DURATION ?= 10
MEASUREMENT_WINDOW_SECONDS ?= 100
TARGET_FPS_ARG := $(if $(strip $(TARGET_FPS)),--target_fps $(TARGET_FPS),)
CONTAINER_NAMES ?= gst0
DENSITY_INCREMENT ?= 1
MKDOCS_IMAGE ?= asc-mkdocs
RESULTS_DIR ?= $(PWD)/benchmark
CAMERA_STREAM ?= camera_to_workload.json
WORKLOAD_DIST ?= workload_to_pipeline.json
VLM_CAMERA_STREAM ?= camera_to_workload_vlm.json
BATCH_SIZE_DETECT ?= 1
BATCH_SIZE_CLASSIFY ?= 1
INFERENCE_INTERVAL ?= 3
REGISTRY ?= true
DOCKER_COMPOSE ?= docker-compose.yml
# Core pinning (benchmark-stream-density only): CORE_TYPE is PCORE, ECORE or LPECORE
CORE_PINNING ?= false
CORE_TYPE ?= ECORE
CORE_PINNING_COMPOSE ?= docker-compose-core_pinning.yml
STREAM_LOOP ?= true
WSL2 ?= $(if $(shell uname -r | grep -i microsoft),true,false)
export WSL2
WINDOWS_PYTHON ?= python.exe
export WINDOWS_PYTHON
WINDOWS_PCM_EXE ?=
export WINDOWS_PCM_EXE
WINDOWS_LHM_DLL ?=
export WINDOWS_LHM_DLL
WINDOWS_GPU_POWER_SENSOR ?=
export WINDOWS_GPU_POWER_SENSOR
WINDOWS_GPU_POWER_ADAPTER ?=
export WINDOWS_GPU_POWER_ADAPTER
ifeq ($(WSL2),true)
DOCKER_COMPOSE := docker-compose-wsl2.yml
endif

# OVMS and VLM defaults
VLM_BACKEND ?= ovms
export VLM_BACKEND
OVMS_ENDPOINT ?= http://ovms-vlm:8000
export OVMS_ENDPOINT
OVMS_MODEL_NAME ?= Qwen/Qwen2.5-VL-7B-Instruct
export OVMS_MODEL_NAME
OVMS_IMAGE ?= $(if $(filter CPU,$(TARGET_DEVICE)),openvino/model_server:2026.3.1,openvino/model_server:2026.3.1-gpu)
export OVMS_IMAGE
OVMS_HOST_PORT ?= 8002
export OVMS_HOST_PORT


TAG ?= latest
RENDER_MODE ?=0
REGISTRY ?= true
# Registry image references
REGISTRY_MODEL_DOWNLOADER ?= intel/model-downloader:$(LP_TAG)
REGISTRY_PIPELINE_RUNNER ?= intel/pipeline-runner-lp:$(LP_TAG)
REGISTRY_BENCHMARK ?= intel/retail-benchmark:$(LP_TAG)

VLM_LOGS_FILE ?= $(PWD)/vlm_loss_prevention.log
LP_VLM_WORKLOAD_ENABLED := $(shell python3 lp-vlm/src/workload_utils.py --camera-config configs/$(CAMERA_STREAM) --has-lp-vlm)
export LP_VLM_WORKLOAD_ENABLED

# Set STREAM_LOOP based on LP_VLM_WORKLOAD_ENABLED
ifeq ($(LP_VLM_WORKLOAD_ENABLED),1)
	STREAM_LOOP_VALUE := false
else
	STREAM_LOOP_VALUE := true
endif

comma := ,
# The VLM services, rabbitmq and minio-service are in the vlm Compose profile.
VLM_PROFILE := $(if $(filter 1,$(LP_VLM_WORKLOAD_ENABLED)),vlm)

PRINT_CAMERA_ABOUT = print_camera_about() { \
	python3 -c 'import json, sys; \
exec("try:\n    with open(sys.argv[1], encoding=\"utf-8\") as config_file:\n        config = json.load(config_file)\nexcept (OSError, ValueError):\n    config = {}"); \
about = config.get("_about", {}) if isinstance(config, dict) else {}; \
about = about if isinstance(about, dict) else {}; \
fields = (("name", "Scenario"), ("summary", "Summary"), ("cameras", "Cameras"), ("why_run_it", "Why run it")); \
lines = [label + ": " + str(about[key]) for key, label in fields if about.get(key)]; \
print("Camera config _about:\n" + "\n".join(lines)) if lines else None' "$$1"; \
}

check-models:
	@chmod +x check_models.sh
	@./check_models.sh models || true

download-models: check-models
	@if ./check_models.sh models; then \
		echo ".....Downloading models....."; \
		if [ "$(REGISTRY)" = "true" ]; then \
			$(MAKE) fetch-model-downloader; \
		else \
			$(MAKE) build-model-downloader; \
		fi; \
		$(MAKE) run-model-downloader; \
	else \
		echo ".....All models already present, skipping download....."; \
	fi

fetch-model-downloader:
	@echo "Fetching model downloader from registry..."
	docker pull $(REGISTRY_MODEL_DOWNLOADER)
	@echo "Model downloader ready"

build-model-downloader: | validate-pipeline-config
	@echo "Building model downloader"
	docker build --build-arg HTTPS_PROXY=${HTTPS_PROXY} --build-arg HTTP_PROXY=${HTTP_PROXY} -t $(REGISTRY_MODEL_DOWNLOADER) -f docker/Dockerfile.downloader .
	@echo "assets downloader completed"

build-lp-images: export COMPOSE_PROFILES = vlm
build-lp-images:
	@echo "Building loss prevention images"
	docker compose -f src/$(DOCKER_COMPOSE) build

MODEL_DOWNLOADER_COMMON = \
    -e HTTP_PROXY=${HTTP_PROXY} \
    -e HTTPS_PROXY=${HTTPS_PROXY} \
    -e http_proxy=${HTTP_PROXY} \
    -e https_proxy=${HTTPS_PROXY} \
    -e LOCAL_UID=$(shell id -u) \
    -e LOCAL_GID=$(shell id -g) \
    -e MODELS_DIR=/workspace/models \
    -e WORKLOAD_DIST=${WORKLOAD_DIST} \
    -e HF_HOME=/root/.cache/huggingface \
    -e HUGGINGFACE_TOKEN=${HUGGINGFACE_TOKEN} \
    -e HF_HUB_DOWNLOAD_TIMEOUT=600 \
    -v "$(shell pwd)/models:/workspace/models" \
    -v "$(shell pwd)/configs:/workspace/configs"

run-model-downloader:
	@echo "Running assets downloader"
	@if [ "$(REGISTRY)" = "true" ]; then \
		echo "Registry mode: using fetched image scripts"; \
		docker run --rm \
			$(MODEL_DOWNLOADER_COMMON) \
			$(REGISTRY_MODEL_DOWNLOADER); \
	else \
		echo "Local mode: using workspace download scripts override"; \
		docker run --rm \
			$(MODEL_DOWNLOADER_COMMON) \
			-v "$(shell pwd)/download-scripts:/workspace/scripts" \
			$(REGISTRY_MODEL_DOWNLOADER) \
			/bin/bash -lc 'bash /workspace/scripts/model-downloader.sh'; \
	fi
	@echo "assets downloader completed"

download-sample-videos: | validate-camera-config
	@echo "Downloading and formatting videos for all cameras in $(CAMERA_STREAM)..."
	python3 download-scripts/download-video.py --camera-config configs/$(CAMERA_STREAM) --format-script performance-tools/benchmark-scripts/format_avc_mp4.sh

update-submodules:
	@echo "Cloning performance tool repositories"
	git submodule deinit -f .
	git submodule update --init --recursive
	@echo "Submodules updated (if any present)."

check-device-env:
	@echo "[INFO] Validating environment configuration..."
	@if [ "$(LP_VLM_WORKLOAD_ENABLED)" = "1" ]; then \
		echo "[INFO] LP VLM flow detected - validating OVMS settings"; \
		if [ "$(VLM_BACKEND)" != "ovms" ]; then \
			echo "[ERROR] VLM_BACKEND must be 'ovms' for LP VLM flow (got: $(VLM_BACKEND))"; \
			exit 1; \
		fi; \
		if [ -z "$(OVMS_ENDPOINT)" ]; then \
			echo "[ERROR] OVMS_ENDPOINT is required when LP VLM flow is enabled"; \
			exit 1; \
		fi; \
		if [ -z "$(OVMS_MODEL_NAME)" ]; then \
			echo "[ERROR] OVMS_MODEL_NAME is required when LP VLM flow is enabled"; \
			exit 1; \
		fi; \
		GRAPH="models/ovms-model/$(OVMS_MODEL_NAME)/graph.pbtxt"; \
		if [ ! -f "$$GRAPH" ]; then \
			echo "[INFO] graph.pbtxt not found, skipping device sync"; \
		else \
			VLM_DEV=$$(jq -r '.workload_pipeline_map.lp_vlm[]? | select((.type // "" | ascii_downcase) == "vlm") | .vlm_device // empty' configs/$(WORKLOAD_DIST) 2>/dev/null | head -1 || true); \
			if [ -z "$$VLM_DEV" ] || [ "$$VLM_DEV" = "null" ]; then VLM_DEV="$(VLM_DEVICE)"; fi; \
			GRAPH_DEV=$$(grep -E '^[[:space:]]*(target_device|device)[[:space:]]*:[[:space:]]*"[^"]+"' "$$GRAPH" | head -1 | sed -E 's/^[[:space:]]*(target_device|device)[[:space:]]*:[[:space:]]*"([^"]+)".*/\2/' || true); \
			if [ -z "$$GRAPH_DEV" ]; then \
				echo "[INFO] No target_device/device field found in $$GRAPH, skipping device sync"; \
			elif [ "$$GRAPH_DEV" = "$$VLM_DEV" ]; then \
				echo "[INFO] graph.pbtxt device already matches $$VLM_DEV"; \
			else \
				echo "[INFO] Updating graph.pbtxt device: $$GRAPH_DEV → $$VLM_DEV"; \
				sed -i -E "0,/^([[:space:]]*(target_device|device)[[:space:]]*:[[:space:]]*\")[^\"]+(\".*)$$/s//\\1$$VLM_DEV\\3/" "$$GRAPH"; \
				echo "[INFO] graph.pbtxt updated to $$VLM_DEV"; \
			fi; \
		fi; \
	else \
		echo "[INFO] Non-VLM flow detected - running non-VLM checks"; \
		if jq -e '.workload_pipeline_map.lp_vlm | type == "array" and length > 0' configs/$(WORKLOAD_DIST) >/dev/null 2>&1; then \
			echo "[INFO] lp_vlm workload exists in configs/$(WORKLOAD_DIST), but camera mapping is currently non-VLM"; \
		fi; \
	fi
	@echo "[INFO] Environment configuration valid"

# Benchmarks use the same compose file without the mcp profile, so the MCP is excluded there.
run run-render-mode run-lp: export COMPOSE_PROFILES = mcp$(if $(VLM_PROFILE),$(comma)$(VLM_PROFILE))
benchmark benchmark-stream-density benchmark-quickstart: export COMPOSE_PROFILES = $(VLM_PROFILE)
# All profiles, so containers left by either a VLM or non-VLM run are removed.
down-lp: export COMPOSE_PROFILES = mcp,vlm

# Check the display first in render mode so a bad DISPLAY fails before submodule and video downloads.
run-lp: $(if $(filter-out 0,$(RENDER_MODE)),validate-display) validate_workload_mapping update-submodules download-sample-videos
	@echo "[INFO] WSL2=$(WSL2) | DOCKER_COMPOSE=$(DOCKER_COMPOSE)"
	@echo "Running loss prevention pipeline"
	@LOG_FILE="vlm_loss_prevention.log"; \
	mkdir -p $$(dirname $$LOG_FILE); \
	[ -f $$LOG_FILE ] || touch $$LOG_FILE; \
	if [ "$(RENDER_MODE)" != "0" ]; then \
		$(MAKE) run-render-mode; \
	else \
		$(MAKE) run; \
	fi


down-lp:	
	docker compose -f src/$(DOCKER_COMPOSE) down	
	@echo "Cleaning up VLM temporary files..."
	@rm -f vlm_loss_prevention.log
	@rm -f lp-vlm/lp-vlm.env
	@echo "VLM cleanup completed"

run: validate_workload_mapping download-sample-videos
	@$(PRINT_CAMERA_ABOUT); \
	print_camera_about "configs/$(CAMERA_STREAM)"
	@echo "Setting up environment for STREAM_LOOP..."
	@mkdir -p results results/vlm-results
	@LOG_FILE="vlm_loss_prevention.log"; \
	    mkdir -p $$(dirname $$LOG_FILE); \
	    [ -f $$LOG_FILE ] || touch $$LOG_FILE
	@if [ "$(REGISTRY)" = "true" ]; then \
		echo "##############Using registry mode - fetching pipeline runner..."; \
		LOCAL_UID=$(shell id -u) LOCAL_GID=$(shell id -g) LP_VLM_WORKLOAD_ENABLED=$(LP_VLM_WORKLOAD_ENABLED) STREAM_LOOP=$(STREAM_LOOP_VALUE) BATCH_SIZE_DETECT=$(BATCH_SIZE_DETECT) BATCH_SIZE_CLASSIFY=$(BATCH_SIZE_CLASSIFY) INFERENCE_INTERVAL=$(INFERENCE_INTERVAL) docker compose -f src/$(DOCKER_COMPOSE) up -d; \
	else \
		LOCAL_UID=$(shell id -u) LOCAL_GID=$(shell id -g) LP_VLM_WORKLOAD_ENABLED=$(LP_VLM_WORKLOAD_ENABLED) STREAM_LOOP=$(STREAM_LOOP_VALUE) BATCH_SIZE_DETECT=$(BATCH_SIZE_DETECT) BATCH_SIZE_CLASSIFY=$(BATCH_SIZE_CLASSIFY) INFERENCE_INTERVAL=$(INFERENCE_INTERVAL) docker compose -f src/$(DOCKER_COMPOSE) up --build -d; \
	fi

validate-display:
	@if [ -z "$(DISPLAY)" ] || ! echo "$(DISPLAY)" | grep -qE "^:[0-9]+(\.[0-9]+)?$$"; then \
		echo "ERROR: Invalid or missing DISPLAY environment variable."; \
		echo "Please set DISPLAY in the format ':<number>' (e.g., ':0')."; \
		echo "Usage: make <target> DISPLAY=:<number>"; \
		echo "Example: make run-lp RENDER_MODE=1 DISPLAY=:0"; \
		exit 1; \
	fi
	@display_num=$$(echo "$(DISPLAY)" | sed -E 's/^:([0-9]+).*/\1/'); \
	if [ ! -S "/tmp/.X11-unix/X$$display_num" ]; then \
		available=$$(ls /tmp/.X11-unix 2>/dev/null | sed -n 's/^X\([0-9][0-9]*\)$$/:\1/p' | tr '\n' ' ' | sed 's/ $$//'); \
		echo "ERROR: DISPLAY=$(DISPLAY) does not exist (no X server socket /tmp/.X11-unix/X$$display_num)."; \
		echo "Available displays on this host: $${available:-none}"; \
		exit 1; \
	fi
	@if ! DISPLAY=$(DISPLAY) timeout 5 xhost >/dev/null 2>&1; then \
		echo "ERROR: DISPLAY=$(DISPLAY) exists but cannot be opened (not authorized or not responding)."; \
		echo "Run from the desktop session, or set XAUTHORITY to the display's authority file."; \
		exit 1; \
	fi

run-render-mode: validate-display validate_workload_mapping download-sample-videos
	@echo "Using DISPLAY=$(DISPLAY)"
	@echo "Using config file: configs/$(CAMERA_STREAM)"
	@echo "Using workload config: configs/$(WORKLOAD_DIST)"
	@$(PRINT_CAMERA_ABOUT); \
	print_camera_about "configs/$(CAMERA_STREAM)"
	@xhost +local:docker
	@LOG_FILE="vlm_loss_prevention.log"; \
		mkdir -p $$(dirname $$LOG_FILE); \
		[ -f $$LOG_FILE ] || touch $$LOG_FILE
	@if [ "$(REGISTRY)" = "true" ]; then \
		echo "##############Using registry mode - fetching pipeline runner..."; \
		mkdir -p results results/vlm-results; \
		LOCAL_UID=$(shell id -u) LOCAL_GID=$(shell id -g) RENDER_MODE=1  LP_VLM_WORKLOAD_ENABLED=$(LP_VLM_WORKLOAD_ENABLED) STREAM_LOOP=$(STREAM_LOOP_VALUE) CAMERA_STREAM=$(CAMERA_STREAM) WORKLOAD_DIST=$(WORKLOAD_DIST) BATCH_SIZE_DETECT=$(BATCH_SIZE_DETECT) BATCH_SIZE_CLASSIFY=$(BATCH_SIZE_CLASSIFY) INFERENCE_INTERVAL=$(INFERENCE_INTERVAL) docker compose -f src/$(DOCKER_COMPOSE) up -d; \
	else \
		docker compose -f src/$(DOCKER_COMPOSE) build; \
		mkdir -p results results/vlm-results; \
		LOCAL_UID=$(shell id -u) LOCAL_GID=$(shell id -g) RENDER_MODE=1 LP_VLM_WORKLOAD_ENABLED=$(LP_VLM_WORKLOAD_ENABLED) STREAM_LOOP=$(STREAM_LOOP_VALUE) CAMERA_STREAM=$(CAMERA_STREAM) WORKLOAD_DIST=$(WORKLOAD_DIST) BATCH_SIZE_DETECT=$(BATCH_SIZE_DETECT) BATCH_SIZE_CLASSIFY=$(BATCH_SIZE_CLASSIFY) INFERENCE_INTERVAL=$(INFERENCE_INTERVAL) docker compose -f src/$(DOCKER_COMPOSE) up --build -d; \
	fi	
	$(MAKE) clean-images

fetch-benchmark:
	@echo "Fetching benchmark image from registry..."
	docker pull $(REGISTRY_BENCHMARK)
	@echo "Benchmark image ready"

build-benchmark:
	@echo "Building benchmark Docker image..."$(REGISTRY)
	@if [ "$(WSL2)" = "true" ]; then \
		echo "WSL2: using Windows host metrics; no collector image required"; \
		"$(WINDOWS_PYTHON)" -c 'import os; assert os.name == "nt", "Windows Python is required"' || { echo "ERROR: Set WINDOWS_PYTHON in Makefile or .env to the Windows python.exe executable using its WSL path."; exit 1; }; \
		"$(WINDOWS_PYTHON)" -m pip install psutil pywin32; \
	elif [ "$(REGISTRY)" = "true" ]; then \
		$(MAKE) fetch-benchmark; \
	else \
		cd performance-tools && $(MAKE) build-benchmark-docker; \
	fi

benchmark: build-benchmark download-sample-videos download-models
	@$(PRINT_CAMERA_ABOUT); \
	print_camera_about "configs/$(CAMERA_STREAM)"
	@mkdir -p $$(dirname $(VLM_LOGS_FILE)); \
	[ -f $(VLM_LOGS_FILE) ] || touch $(VLM_LOGS_FILE); \
	RUN_TAG=$$(python3 src/validate-configs.py --get-run-tag --camera-config configs/$(CAMERA_STREAM) --pipeline-config configs/$(WORKLOAD_DIST) 2>/dev/null || echo "default__unknown"); \
	RUN_TIMESTAMP=$$(date +%Y-%m-%dT%H-%M-%S); \
	RUN_DIR="$(RESULTS_DIR)/$${RUN_TAG}__$${RUN_TIMESTAMP}"; \
	mkdir -p "$$RUN_DIR"; \
	echo "Running benchmark in: $$RUN_DIR"; \
	cd performance-tools/benchmark-scripts && \
	export MULTI_STREAM_MODE=1 && \
	export LP_VLM_WORKLOAD_ENABLED=$(LP_VLM_WORKLOAD_ENABLED) && \
	export STREAM_LOOP=$(STREAM_LOOP_VALUE) && \
	( \
		python3 -m venv venv && \
		. venv/bin/activate && \
		pip3 install -r requirements.txt && \
		python3 benchmark.py \
			--compose_file ../../src/$(DOCKER_COMPOSE) \
			--pipelines $(PIPELINE_COUNT) \
			--results_dir "$$RUN_DIR" \
			$$(if [ "$(REGISTRY)" = "true" ]; then echo "--benchmark_type=reg"; fi); \
		deactivate \
	)



benchmark-stream-density: build-benchmark download-sample-videos download-models
	@$(PRINT_CAMERA_ABOUT); \
	print_camera_about "configs/$(CAMERA_STREAM)"
	@if [ "$(OOM_PROTECTION)" = "0" ]; then \
        echo "╔════════════════════════════════════════════════════════════╗";\
		echo "║ WARNING                                                    ║";\
		echo "║                                                            ║";\
		echo "║ OOM Protection is DISABLED. This test may:                 ║";\
		echo "║ • Cause system instability or crashes                      ║";\
		echo "║ • Require hard reboot if system becomes unresponsive       ║";\
		echo "║ • Result in data loss in other applications                ║";\
		echo "║                                                            ║";\
		echo "║ Press Ctrl+C now to cancel, or wait 5 seconds...           ║";\
		echo "╚════════════════════════════════════════════════════════════╝";\
		sleep 5;\
    fi
	@mkdir -p $$(dirname $(VLM_LOGS_FILE)); \
	[ -f $(VLM_LOGS_FILE) ] || touch $(VLM_LOGS_FILE); \
	RUN_TAG=$$(python3 src/validate-configs.py --get-run-tag --camera-config configs/$(CAMERA_STREAM) --pipeline-config configs/$(WORKLOAD_DIST) 2>/dev/null || echo "default__unknown"); \
	RUN_TIMESTAMP=$$(date +%Y-%m-%dT%H-%M-%S); \
	RUN_DIR="$(RESULTS_DIR)/$${RUN_TAG}__$${RUN_TIMESTAMP}"; \
	mkdir -p "$$RUN_DIR"; \
	echo "Running benchmark in: $$RUN_DIR"; \
	CORE_PINNING_COMPOSE_ARG=""; \
	case "$(CORE_PINNING)" in \
		true|True|TRUE|1) \
			CPUSET=$$(bash src/get-core-types.sh $(CORE_TYPE)) || { echo "ERROR: failed to get cores for CORE_TYPE='$(CORE_TYPE)' (expected PCORE, ECORE or LPECORE)"; exit 1; }; \
			export CPUSET; \
			CORE_PINNING_COMPOSE_ARG="--compose_file ../../src/$(CORE_PINNING_COMPOSE)"; \
			echo "Core pinning enabled: CORE_TYPE=$(CORE_TYPE) CPUSET=$$CPUSET override=$(CORE_PINNING_COMPOSE)"; \
			printf 'CORE_TYPE=%s\nCPUSET=%s\nROUND_ROBIN_COUNT=%s\n' "$(CORE_TYPE)" "$$CPUSET" "$(ROUND_ROBIN_COUNT)" > "$$RUN_DIR/core_pinning.txt" ;; \
		false|False|FALSE|0|"") ;; \
		*) echo "ERROR: invalid CORE_PINNING='$(CORE_PINNING)' (expected true or false)"; exit 1 ;; \
	esac; \
	cd performance-tools/benchmark-scripts && \
	export MULTI_STREAM_MODE=1 && \
	export STREAM_LOOP=$(STREAM_LOOP_VALUE) && \
    ( \
	python3 -m venv venv && \
	. venv/bin/activate && \
	pip3 install -r requirements.txt && \
	python3 benchmark.py \
		--compose_file ../../src/$(DOCKER_COMPOSE) \
		$$CORE_PINNING_COMPOSE_ARG \
		--init_duration $(INIT_DURATION) \
		--measurement_window_seconds $(MEASUREMENT_WINDOW_SECONDS) \
		$(TARGET_FPS_ARG) \
		--container_names $(CONTAINER_NAMES) \
		--density_increment $(DENSITY_INCREMENT) \
		--results_dir "$$RUN_DIR" \
		$$(if [ "$(REGISTRY)" = "true" ]; then echo "--benchmark_type=reg"; fi); \
	deactivate \
	)
	
benchmark-quickstart: download-models download-sample-videos
	@$(PRINT_CAMERA_ABOUT); \
	print_camera_about "configs/$(CAMERA_STREAM)"
	@if [ "$(WSL2)" = "true" ]; then \
		$(MAKE) build-benchmark; \
	elif [ "$(REGISTRY)" = "true" ]; then \
		echo "Using registry mode - skipping benchmark container build..."; \
	else \
		echo "Building benchmark container locally..."; \
		$(MAKE) build-benchmark; \
	fi
	@mkdir -p $$(dirname $(VLM_LOGS_FILE)); \
	[ -f $(VLM_LOGS_FILE) ] || touch $(VLM_LOGS_FILE); \
	RUN_TAG=$$(python3 src/validate-configs.py --get-run-tag --camera-config configs/$(CAMERA_STREAM) --pipeline-config configs/$(WORKLOAD_DIST) 2>/dev/null || echo "default__unknown"); \
	RUN_TIMESTAMP=$$(date +%Y-%m-%dT%H-%M-%S); \
	RUN_DIR="$(RESULTS_DIR)/$${RUN_TAG}__$${RUN_TIMESTAMP}"; \
	mkdir -p "$$RUN_DIR"; \
	echo "Running benchmark in: $$RUN_DIR"; \
	cd performance-tools/benchmark-scripts && \
	export MULTI_STREAM_MODE=1 && \
	export STREAM_LOOP=$(STREAM_LOOP_VALUE) && \
	( \
	python3 -m venv venv && \
	. venv/bin/activate && \
	pip3 install -r requirements.txt && \
	python3 benchmark.py --compose_file ../../src/$(DOCKER_COMPOSE) --pipelines $(PIPELINE_COUNT) --results_dir "$$RUN_DIR" $$(if [ "$(REGISTRY)" = "true" ]; then echo "--benchmark_type=reg"; fi) \
	) && \
	$(MAKE) -C "$(CURDIR)" consolidate-metrics TARGET_DIR="$$RUN_DIR"

clean-images:
	@echo "Cleaning up dangling Docker images..."
	@docker image prune -f
	@echo "Cleaning up unused Docker images..."
	@docker images -f "dangling=true" -q | xargs -r docker rmi
	@echo "Dangling images cleaned up"

clean-containers:
	@echo "Cleaning up stopped containers..."
	@docker container prune -f
	@echo "Stopped containers cleaned up"

clean-all:
	@echo "Cleaning up all unused Docker resources..."
	@docker system prune -f
	@echo "Cleaning up build cache..."
	@docker builder prune -f
	@echo "All unused Docker resources cleaned up"

clean-project-images:
	@echo "Cleaning up project-specific images..."
	@docker rmi $(REGISTRY_MODEL_DOWNLOADER) $(REGISTRY_PIPELINE_RUNNER) 2>/dev/null || true
	@echo "Project images cleaned up"

docs: clean-docs
	mkdocs build
	mkdocs serve -a localhost:8008

docs-builder-image:
	docker build \
		-f Dockerfile.docs \
		-t $(MKDOCS_IMAGE) \
		.

build-docs: docs-builder-image
	docker run --rm \
		-u $(shell id -u):$(shell id -g) \
		-v $(PWD):/docs \
		-w /docs \
		$(MKDOCS_IMAGE) \
		build

serve-docs: docs-builder-image
	docker run --rm \
		-it \
		-u $(shell id -u):$(shell id -g) \
		-p 8008:8000 \
		-v $(PWD):/docs \
		-w /docs \
		$(MKDOCS_IMAGE)

clean-docs:
	rm -rf docs/

validate_workload_mapping:
	python3 src/validate-configs.py --validate-workload-mapping --camera-config configs/$(CAMERA_STREAM) --pipeline-config configs/$(WORKLOAD_DIST)
	@$(MAKE) --no-print-directory check-device-env

validate-pipeline-config:
	@echo "Validating pipeline configuration..."
	@python3 src/validate-configs.py --validate-pipeline --pipeline-config configs/$(WORKLOAD_DIST)

validate-camera-config:
	@echo "Validating camera configuration..."
	@python3 src/validate-configs.py --validate-camera --camera-config configs/$(CAMERA_STREAM)

validate-all-configs:
	@echo "Validating all configuration files..."
	@python3 src/validate-configs.py --validate-all

.PHONY: combined-report
combined-report:
	@python3 -m venv performance-tools/benchmark-scripts/venv && \
	performance-tools/benchmark-scripts/venv/bin/python -m pip install \
		-r performance-tools/benchmark-scripts/requirements.txt && \
	performance-tools/benchmark-scripts/venv/bin/python \
		performance-tools/benchmark-scripts/compare_stream_density.py \
		--results-dir "$(RESULTS_DIR)" $(REPORT_ARGS)

consolidate-metrics:
	@TARGET_DIR="$(TARGET_DIR)"; \
	if [ -z "$$TARGET_DIR" ]; then TARGET_DIR=$$(ls -td $(RESULTS_DIR)/*/ 2>/dev/null | head -1 | sed 's|/$$||'); fi; \
	TARGET_DIR=$${TARGET_DIR:-$(RESULTS_DIR)}; \
	echo "Consolidating metrics for: $$TARGET_DIR"; \
	cd performance-tools/benchmark-scripts && \
	( \
	python3 -m venv venv && \
	. venv/bin/activate && \
	pip install -r requirements.txt && \
	python3 consolidate_multiple_run_of_metrics.py --root_directory "$$TARGET_DIR" --output "$$TARGET_DIR/metrics.csv" && \
	deactivate \
	)

plot-metrics:
	@TARGET_DIR=$$(ls -td $(RESULTS_DIR)/*/ 2>/dev/null | head -1 | sed 's|/$$||'); \
	TARGET_DIR=$${TARGET_DIR:-$(RESULTS_DIR)}; \
	echo "Plotting metrics from: $$TARGET_DIR"; \
	cd performance-tools/benchmark-scripts && \
	( \
	python3 -m venv venv && \
	. venv/bin/activate && \
	pip install -r requirements.txt && \
	python3 usage_graph_plot.py --dir "$$TARGET_DIR" && \
	deactivate \
	)

# ---------- Loss Prevention MCP sensor service ----------
.PHONY: mcp-build mcp-image mcp-up mcp-down mcp-seed mcp-bench mcp-test mcp-import

MCP_COMPOSE ?= src/$(DOCKER_COMPOSE)
LP_MCP_PORT ?= 9100
# The MCP's background watcher reads this camera config and lane for live ingestion.
LP_LANE ?= lane-1
export CAMERA_STREAM LP_LANE LP_MCP_PORT
mcp-build mcp-image mcp-up mcp-down mcp-seed mcp-import mcp-bench: export COMPOSE_PROFILES = mcp

mcp-build:
	@docker compose -f $(MCP_COMPOSE) build lp-mcp-service

# REGISTRY=true (default) pulls intel/lp-mcp:$(LP_TAG); REGISTRY=false builds from mcp-service/.
mcp-image:
	@if [ "$(REGISTRY)" = "true" ]; then \
		echo "Pulling MCP image intel/lp-mcp:$(LP_TAG) from registry..."; \
		if ! docker compose -f $(MCP_COMPOSE) pull -q lp-mcp-service >/dev/null 2>&1; then \
			echo "MCP image not available in registry; building it locally from mcp-service/..."; \
			$(MAKE) --no-print-directory mcp-build; \
		fi; \
	else \
		echo "Building MCP image locally from mcp-service/..."; \
		$(MAKE) --no-print-directory mcp-build; \
	fi

# Start only the MCP service (make run / run-lp start it with the rest of the stack).
mcp-up: mcp-image
	@docker compose -f $(MCP_COMPOSE) up -d --no-deps lp-mcp-service
	@echo "LP MCP service: http://localhost:$(LP_MCP_PORT)/mcp (older results: make mcp-import)"

mcp-down:
	@docker compose -f $(MCP_COMPOSE) rm -sf lp-mcp-service

mcp-seed:
	@docker compose -f $(MCP_COMPOSE) exec lp-mcp-service python /app/scripts/seed_demo.py

# Manual backfill of non-VLM JSONL output (live runs are ingested by the watcher).
mcp-import:
	@docker compose -f $(MCP_COMPOSE) exec lp-mcp-service \
		python /app/scripts/import_jsonl.py --results-dir /results \
		--camera-config /configs/$(CAMERA_STREAM) --lane $(LP_LANE) \
		$(if $(strip $(IMPORT_SINCE_MS)),--since-ms $(IMPORT_SINCE_MS),)

# Clean benchmark run: preload history, durable log only, no hub fan-out.
mcp-bench: mcp-image
	LP_EVENT_DELIVERY=off SEED_DEMO=true docker compose -f $(MCP_COMPOSE) up -d --no-deps lp-mcp-service

mcp-test:
	cd mcp-service && python3 -m pytest -q
