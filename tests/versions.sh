# shellcheck shell=bash
# Versions of the test environment. Sourced by tests/kind/*.sh, the Makefile and CI.
# Every value can be overridden from the environment, e.g. CNPG_VERSION=1.30.3 make kind-up
KIND_VERSION="${KIND_VERSION:-v0.33.0}"
KIND_NODE_IMAGE="${KIND_NODE_IMAGE:-kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5}"
# v1.22.0: the webhook never creates its CA secret (cert-manager-webhook-ca) on
# kind/Kubernetes 1.37 and stays unready, with no error logged. Retry on the next patch.
CERT_MANAGER_VERSION="${CERT_MANAGER_VERSION:-v1.21.4}"
CNPG_VERSION="${CNPG_VERSION:-1.31.0}"
BARMAN_PLUGIN_VERSION="${BARMAN_PLUGIN_VERSION:-v0.16.0}"
PROMETHEUS_OPERATOR_VERSION="${PROMETHEUS_OPERATOR_VERSION:-v0.96.0}"
