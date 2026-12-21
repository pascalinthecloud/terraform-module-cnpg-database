# Tests of the module. See "Testing" in README.md.
#
#   make test-unit            mocked tofu/terraform test, no cluster needed (seconds)
#   make kind-up              kind cluster with CNPG, Barman plugin, cert-manager, S3
#   make test-integration     Go/Terratest suite against that cluster (~15-25 min)
#   make kind-down            delete the kind cluster
#   make docs-check           reference pages in docs/ list every input and output (needs Node)
#
# Variables: TF=tofu|terraform, CNPG_VERSION=1.30.3, RUN=TestRecovery (a single test),
# KUBERNETES_PROVIDER_VERSION=2.8.0 (default: newest), KEEP_ON_FAILURE=1 (leave namespaces and state of failed tests for debugging).

SHELL := /usr/bin/env bash

# terraform if it runs (a tfenv shim without a version does not), else tofu
TF ?= $(shell terraform version >/dev/null 2>&1 && echo terraform || echo tofu)
KIND_KUBECONFIG ?= $(CURDIR)/.kind/kubeconfig
RUN ?= .
PARALLEL ?= 4
TIMEOUT ?= 75m

# Exported and read as "$$RUN" in the recipe, never pasted into it: free text (CI input).
export KIND_KUBECONFIG RUN OPERATOR_UPGRADE_TO

.PHONY: test test-unit test-integration kind-up kind-down fmt-check docs-check

test: test-unit test-integration

test-unit:
	$(TF) init -backend=false -input=false >/dev/null
	$(TF) test -test-directory=tests/unit

kind-up:
	tests/kind/up.sh

kind-down:
	tests/kind/down.sh

test-integration:
	cd tests/integration && \
	  TF_BINARY=$(TF) CNPG_VERSION=$$(source ../versions.sh && echo $$CNPG_VERSION) \
	  go test -count=1 -v -timeout $(TIMEOUT) -parallel $(PARALLEL) -run "$$RUN" ./...

docs-check:
	node docs/scripts/check-reference.mjs

fmt-check:
	$(TF) fmt -check -recursive
	test -z "$$(gofmt -l tests/integration)"
