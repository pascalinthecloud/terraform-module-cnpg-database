#!/usr/bin/env bash
# Create (or reuse) the kind cluster for the integration tests and install everything
# the module depends on: cert-manager, CloudNativePG, the Barman Cloud Plugin, the
# External Secrets Operator, the PodMonitor CRD, a PriorityClass and an S3-compatible
# object store.
#
# The kubeconfig is written to .kind/kubeconfig (or $KIND_KUBECONFIG); the default
# ~/.kube/config is never touched.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../versions.sh
source "$ROOT/tests/versions.sh"

CLUSTER_NAME="${KIND_CLUSTER_NAME:-cnpg-module-test}"
export KUBECONFIG="${KIND_KUBECONFIG:-$ROOT/.kind/kubeconfig}"
BIN_DIR="$ROOT/.kind/bin"
mkdir -p "$BIN_DIR" "$(dirname "$KUBECONFIG")"

log() { printf '\n==> %s\n' "$*"; }

# After a kernel upgrade without a reboot, the modules of the running kernel are gone.
# kube-proxy then cannot load the NAT modules, Services do not work inside kind, and
# the setup only times out later (CoreDNS and the cert-manager webhook stay unready).
if [[ "$(uname -s)" == "Linux" && ! -d "/lib/modules/$(uname -r)" ]]; then
  echo "error: /lib/modules/$(uname -r) is missing: the kernel was upgraded without a reboot." >&2
  echo "       Reboot, then run this again (kind needs to load netfilter/NAT modules)." >&2
  exit 1
fi

# kind: use the pinned version, downloaded into .kind/bin, unless one is on PATH.
KIND="$(command -v kind || true)"
if [[ -z "$KIND" ]]; then
  KIND="$BIN_DIR/kind"
  if [[ ! -x "$KIND" ]] || ! "$KIND" version | grep -q "$KIND_VERSION"; then
    log "Downloading kind $KIND_VERSION"
    os="$(uname -s | tr '[:upper:]' '[:lower:]')"
    arch="$(uname -m)"; [[ "$arch" == "x86_64" ]] && arch=amd64; [[ "$arch" == "aarch64" ]] && arch=arm64
    curl -fsSLo "$KIND" "https://kind.sigs.k8s.io/dl/$KIND_VERSION/kind-$os-$arch"
    chmod +x "$KIND"
  fi
fi

if "$KIND" get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  log "Reusing kind cluster $CLUSTER_NAME"
  "$KIND" export kubeconfig --name "$CLUSTER_NAME" --kubeconfig "$KUBECONFIG"
else
  log "Creating kind cluster $CLUSTER_NAME"
  "$KIND" create cluster --name "$CLUSTER_NAME" --image "$KIND_NODE_IMAGE" \
    --config "$ROOT/tests/kind/cluster.yaml" --kubeconfig "$KUBECONFIG" --wait 3m
fi

log "Installing cert-manager $CERT_MANAGER_VERSION"
kubectl apply --server-side -f \
  "https://github.com/cert-manager/cert-manager/releases/download/$CERT_MANAGER_VERSION/cert-manager.yaml"
kubectl -n cert-manager rollout status deploy --timeout=10m

log "Installing CloudNativePG $CNPG_VERSION"
kubectl apply --server-side --force-conflicts -f \
  "https://github.com/cloudnative-pg/cloudnative-pg/releases/download/v$CNPG_VERSION/cnpg-$CNPG_VERSION.yaml"
kubectl -n cnpg-system rollout status deploy/cnpg-controller-manager --timeout=10m

log "Installing the Barman Cloud Plugin $BARMAN_PLUGIN_VERSION"
kubectl apply --server-side --force-conflicts -f \
  "https://github.com/cloudnative-pg/plugin-barman-cloud/releases/download/$BARMAN_PLUGIN_VERSION/manifest.yaml"
kubectl -n cnpg-system rollout status deploy/barman-cloud --timeout=10m

# The release manifest installs into the default namespace.
log "Installing the External Secrets Operator $EXTERNAL_SECRETS_VERSION"
kubectl apply --server-side --force-conflicts -f \
  "https://github.com/external-secrets/external-secrets/releases/download/$EXTERNAL_SECRETS_VERSION/external-secrets.yaml"
kubectl -n default rollout status deploy --timeout=10m

log "Installing the PodMonitor CRD ($PROMETHEUS_OPERATOR_VERSION)"
kubectl apply --server-side -f \
  "https://raw.githubusercontent.com/prometheus-operator/prometheus-operator/$PROMETHEUS_OPERATOR_VERSION/example/prometheus-operator-crd/monitoring.coreos.com_podmonitors.yaml"

log "Installing test fixtures (PriorityClass, S3 object store)"
kubectl apply -f "$ROOT/tests/kind/manifests/"
kubectl -n s3 rollout status deploy/s3 --timeout=10m

# The CNPG webhooks can lag behind the Deployment becoming ready: wait until the
# API server accepts a Cluster through them, so the first test does not race it.
log "Waiting for the CloudNativePG webhooks"
for _ in $(seq 1 60); do
  if kubectl apply --dry-run=server -f - >/dev/null 2>&1 <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: webhook-probe
  namespace: default
spec:
  instances: 1
  storage:
    size: 1Gi
EOF
  then
    break
  fi
  sleep 5
done

log "Ready. KUBECONFIG=$KUBECONFIG (CNPG $CNPG_VERSION)"
