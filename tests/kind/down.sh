#!/usr/bin/env bash
# Delete the kind cluster created by up.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLUSTER_NAME="${KIND_CLUSTER_NAME:-cnpg-module-test}"
KUBECONFIG_PATH="${KIND_KUBECONFIG:-$ROOT/.kind/kubeconfig}"
KIND="$(command -v kind || echo "$ROOT/.kind/bin/kind")"

"$KIND" delete cluster --name "$CLUSTER_NAME" --kubeconfig "$KUBECONFIG_PATH"
