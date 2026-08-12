SHELL := /usr/bin/env bash

# Leave empty to resolve the latest stable GitHub release at run time.
REKOR_V1_VERSION ?=
REKOR_V2_VERSION ?=
VUS ?= 20
DURATION ?= 60s
WARMUP ?= 10s
PAYLOAD_BYTES ?= 128

export REKOR_V1_VERSION REKOR_V2_VERSION VUS DURATION WARMUP PAYLOAD_BYTES

.PHONY: help doctor up-v1 down-v1 up-v2 down-v2 benchmark benchmark-v1 benchmark-v2 report clean

help: ## Show available targets
	@awk 'BEGIN {FS = ":.*## "; printf "Usage: make <target> [VUS=20 DURATION=60s]\n\n"} /^[a-zA-Z0-9_-]+:.*## / {printf "  %-18s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

doctor: ## Check local benchmark prerequisites
	@./scripts/doctor.sh

up-v1: ## Start a clean Rekor v1 benchmark stack
	@./scripts/stack.sh up v1

down-v1: ## Stop Rekor v1 and remove benchmark volumes
	@./scripts/stack.sh down v1

up-v2: ## Start a clean Rekor v2 POSIX benchmark stack
	@./scripts/stack.sh up v2

down-v2: ## Stop Rekor v2 and remove benchmark volumes
	@./scripts/stack.sh down v2

benchmark: ## Benchmark v1 then v2 and render one comparison report
	@./scripts/benchmark.sh all

benchmark-v1: ## Benchmark only Rekor v1
	@./scripts/benchmark.sh v1

benchmark-v2: ## Benchmark only Rekor v2
	@./scripts/benchmark.sh v2

report: ## Re-render REPORT_DIR (defaults to the latest run)
	@./scripts/report.py render "$${REPORT_DIR:-results/latest}"

clean: ## Remove generated reports and local benchmark state
	@./scripts/clean.sh
