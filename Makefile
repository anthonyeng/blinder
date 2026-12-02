# Blinder — common commands. `make help` lists them.
SHELL := /bin/bash
UNAME_S := $(shell uname -s)
UNAME_M := $(shell uname -m)
# PUBLIC_HOST=auto (or a stale address) becomes this Mac's current address at every start
# (scripts/public-host.sh); the shell's value wins over .env in Compose and in the server.
COMPOSE := PUBLIC_HOST="$$(./scripts/public-host.sh)" docker compose
INFRA := postgres qdrant minio redpanda redpanda-init livekit otel-collector tempo prometheus grafana
RUN_DIR := .run

# Docker on the Mac (Colima) cannot forward UDP, which an iPhone's WebRTC video needs, so
# `make dev` runs LiveKit natively when it is installed (brew install livekit).
NATIVE_LIVEKIT := $(shell command -v livekit-server >/dev/null 2>&1 && echo 1)
DEV_INFRA := $(if $(NATIVE_LIVEKIT),$(filter-out livekit,$(INFRA)),$(INFRA))

# On Apple silicon PaddleOCR cannot run in a Linux container, so the OCR worker runs natively.
ifeq ($(UNAME_S)-$(UNAME_M),Darwin-arm64)
  NATIVE_OCR := 1
endif

.PHONY: help env infra up down lite dev dev-stop ocr-native ocr-stop logs ps migrate \
        test test-server test-dashboard test-ios lint fmt models ios simulate-phone testset eval report clean-data \
        aws-bootstrap aws-plan aws-apply aws-secrets aws-build aws-deploy aws-stop aws-start aws-destroy aws-outputs

# On the Mac one virtualenv holds everything (vision + PaddleOCR); Linux ARM has no Paddle wheel.
ifeq ($(UNAME_S),Darwin)
  UV_EXTRAS := --extra vision --extra ocr
else ifeq ($(UNAME_M),x86_64)
  UV_EXTRAS := --extra vision --extra ocr
else
  UV_EXTRAS := --extra vision
endif

help:
	@grep -E '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | column -t -s $$'\t'

env: ## Create .env with random secrets (PUBLIC_HOST=auto follows the LAN IP)
	@./scripts/make-env.sh

infra: ## Start only the infrastructure containers
	$(COMPOSE) up -d $(INFRA)

up: ## Start EVERYTHING (containers + native OCR worker on Apple silicon)
	@test -f .env || ./scripts/make-env.sh
	$(COMPOSE) up -d --build $(if $(NATIVE_OCR),,--profile ocr)
ifdef NATIVE_OCR
	@$(MAKE) --no-print-directory ocr-native
endif
	@echo "Dashboard http://localhost:3000  API http://localhost:8000  Grafana http://localhost:3001"

down: ## Stop everything (data volumes are kept)
	-@$(MAKE) --no-print-directory ocr-stop dev-stop
	$(COMPOSE) --profile ocr --profile gpu --profile lite down

lite: ## Fallback mode: Postgres + ONE native API process (no Kafka/LiveKit/GPU, CPU models)
	@test -f .env || ./scripts/make-env.sh
	$(COMPOSE) up -d postgres
	cd server && PUBLIC_HOST="$$(../scripts/public-host.sh)" BLINDER_MODE=lite uv run $(UV_EXTRAS) blinder api --migrate

lite-docker: ## Fallback mode fully in Docker (x86 hosts: OCR included; ARM: no OCR)
	@test -f .env || ./scripts/make-env.sh
	$(COMPOSE) --profile lite up -d --build postgres api-lite

dev: ## Infra in Docker, all Python services natively (fast reload, MPS on the Mac)
	@test -f .env || ./scripts/make-env.sh
	$(if $(NATIVE_LIVEKIT),-$(COMPOSE) stop livekit)
	$(COMPOSE) up -d $(DEV_INFRA)
	./scripts/dev.sh start

dev-stop: ## Stop the native Python services started by `make dev`
	-@./scripts/dev.sh stop

ocr-native: ## Run the PaddleOCR worker natively (Apple silicon)
	@./scripts/dev.sh start-one worker-ocr

ocr-stop:
	-@./scripts/dev.sh stop-one worker-ocr

logs: ## Follow container logs
	$(COMPOSE) logs -f --tail=50

ps:
	$(COMPOSE) ps

migrate: ## Apply database migrations (host)
	cd server && uv run alembic upgrade head

test: test-server test-dashboard test-ios ## Run every test suite

test-server: ## pytest: unit + integration (needs `make infra` for Postgres)
	cd server && uv run $(UV_EXTRAS) pytest -m "not models and not live" $(ARGS)

test-models: ## slow tests that load the real models (SigLIP 2, YOLO, PaddleOCR)
	cd server && uv run $(UV_EXTRAS) pytest -m models $(ARGS)

test-dashboard: ## Playwright end-to-end tests against a mock API
	cd dashboard && npm run test:e2e

test-ios: ## XCTest on the iOS simulator
	cd ios-app && ./scripts/test.sh

lint: ## ruff + mypy + eslint + prettier + swiftlint
	cd server && uv run ruff check . ../tests/eval ../tests/report ../tests/testset && uv run ruff format --check . && uv run mypy
	cd dashboard && npm run lint && npm run format:check
	cd ios-app && swiftlint --strict

fmt: ## Auto-format Python and TypeScript
	cd server && uv run ruff format . && uv run ruff check --fix .
	cd dashboard && npm run format

models: ## Download model weights (SigLIP 2, YOLO, PaddleOCR) once, then copy them into the Docker volume
	cd server && uv run $(UV_EXTRAS) blinder models
	docker volume create blinder_models >/dev/null
	docker run --rm -v blinder_models:/models -v "$(CURDIR)/models/weights:/src:ro" alpine:3.22 \
	  sh -c 'cp -a /src/. /models/ && chown -R 10001:10001 /models'
	@echo "models ready in models/weights and in the blinder_models Docker volume"

ios: ## Generate the Xcode project (XcodeGen) and build for the simulator
	cd ios-app && xcodegen generate && ./scripts/build.sh

simulate-phone: ## No iPhone? Publish a test-set walk into LiveKit as the phone (WALK=proxy-00-en)
	./scripts/simulate-phone.sh $(or $(WALK),proxy-00-en)

testset: ## Build the synthetic proxy walks (until the recorded walks exist)
	cd server && uv run $(UV_EXTRAS) python ../tests/testset/synthetic/build.py

eval: ## Calibration run (threshold 0) over the whole test set; ARGS="--no-tts" to save credits
	cd server && uv run $(UV_EXTRAS) python ../tests/eval/run.py --threshold 0 $(ARGS)

report: ## results.md + charts from the newest (by time) calibration run (CONFIRM=<run dir> optional)
	cd server && uv run $(UV_EXTRAS) python ../tests/report/make_report.py \
	  --calibration "$$(ls -td ../tests/eval/runs/*-t0.00 | head -1)" $(if $(CONFIRM),--confirm $(CONFIRM),)

clean-data: ## Delete ALL stored frames, vectors and images (keeps question history)
	cd server && uv run blinder cleanup --all

# ------------------------------------------------------------------ AWS (infra/aws, see its README)
# Profile and region: AWS_PROFILE (default blinder), AWS_REGION (default eu-central-1).
aws-bootstrap: ## AWS: once - the OpenTofu state bucket (writes infra/aws/backend.hcl)
	./scripts/aws/bootstrap.sh

aws-plan: ## AWS: show what aws-apply would change
	./scripts/aws/tf.sh plan

aws-apply: ## AWS: create or update the infrastructure (asks before changing anything)
	./scripts/aws/tf.sh apply

aws-secrets: ## AWS: put the API keys (.env) and generated secrets into Secrets Manager
	./scripts/aws/secrets.sh

aws-build: ## AWS: build both images in CodeBuild from the committed code (DIRTY=1 to include changes)
	./scripts/aws/build.sh $(if $(DIRTY),--dirty,)

aws-deploy: ## AWS: run the newest build (TAG=<sha> to pick one) and print the app URL
	./scripts/aws/deploy.sh $(TAG)

aws-stop: ## AWS: pause between demos (containers 0, LiveKit off, database stopped)
	./scripts/aws/stop.sh

aws-start: ## AWS: resume after aws-stop
	./scripts/aws/start.sh

aws-destroy: ## AWS: delete everything (asks you to type the region first)
	./scripts/aws/destroy.sh

aws-outputs: ## AWS: the app URL, LiveKit URL and resource names
	./scripts/aws/tf.sh output
