# Blinder — common commands. `make help` lists them.
SHELL := /bin/bash
UNAME_S := $(shell uname -s)
UNAME_M := $(shell uname -m)
COMPOSE := docker compose
INFRA := postgres qdrant minio redpanda redpanda-init livekit otel-collector tempo prometheus grafana
RUN_DIR := .run

# On Apple silicon PaddleOCR cannot run in a Linux container, so the OCR worker runs natively.
ifeq ($(UNAME_S)-$(UNAME_M),Darwin-arm64)
  NATIVE_OCR := 1
endif

.PHONY: help env infra up down lite dev dev-stop ocr-native ocr-stop logs ps migrate \
        test test-server test-dashboard test-ios lint fmt models ios eval report clean-data

help:
	@grep -E '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | column -t -s $$'\t'

env: ## Create .env with random secrets and this machine's LAN IP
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

lite: ## Fallback mode: Postgres + one API process, no Kafka/LiveKit/GPU
	@test -f .env || ./scripts/make-env.sh
	$(COMPOSE) --profile lite up -d --build postgres api-lite

dev: ## Infra in Docker, all Python services natively (fast reload, MPS on the Mac)
	@test -f .env || ./scripts/make-env.sh
	$(COMPOSE) up -d $(INFRA)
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

test-server: ## pytest (unit); `make test-server ARGS="-m integration"` for the DB-backed ones
	cd server && uv run --extra vision pytest $(ARGS)

test-dashboard: ## Playwright end-to-end tests against a mock API
	cd dashboard && npm run test:e2e

test-ios: ## XCTest on the iOS simulator
	cd ios-app && ./scripts/test.sh

lint: ## ruff + mypy + eslint + prettier + swiftlint
	cd server && uv run ruff check . && uv run ruff format --check . && uv run mypy
	cd dashboard && npm run lint && npm run format:check
	cd ios-app && swiftlint --strict

fmt: ## Auto-format Python and TypeScript
	cd server && uv run ruff format . && uv run ruff check --fix .
	cd dashboard && npm run format

models: ## Download model weights (SigLIP 2, YOLO, YuNet) into models/
	cd server && uv run --extra vision python -m blinder.models_download

ios: ## Generate the Xcode project (XcodeGen) and build for the simulator
	cd ios-app && xcodegen generate && ./scripts/build.sh

eval: ## Replay the test set through the running pipeline and score it
	cd server && uv run --extra vision python -m tests_eval.run --testset ../tests/testset

report: ## Build tests/report/results.md + charts from the latest eval run
	cd server && uv run --extra vision python -m tests_eval.report

clean-data: ## Delete ALL stored frames, vectors and images (keeps question history)
	cd server && uv run blinder cleanup --all
