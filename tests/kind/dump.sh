#!/usr/bin/env bash
# Collect diagnostics of the kind test cluster into a directory (CI artifact).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export KUBECONFIG="${KIND_KUBECONFIG:-$ROOT/.kind/kubeconfig}"
OUT="${1:-$ROOT/.kind/diagnostics}"
mkdir -p "$OUT"

kubectl get nodes -o wide >"$OUT/nodes.txt" 2>&1
kubectl get pods -A -o wide >"$OUT/pods.txt" 2>&1
kubectl get events -A --sort-by=.lastTimestamp >"$OUT/events.txt" 2>&1
kubectl get clusters.postgresql.cnpg.io,databases.postgresql.cnpg.io,backups.postgresql.cnpg.io,scheduledbackups.postgresql.cnpg.io,objectstores.barmancloud.cnpg.io -A -o yaml >"$OUT/cnpg-objects.yaml" 2>&1
kubectl -n cnpg-system logs deploy/cnpg-controller-manager --tail=2000 >"$OUT/cnpg-operator.log" 2>&1
kubectl -n cnpg-system logs deploy/barman-cloud --tail=2000 >"$OUT/barman-cloud-plugin.log" 2>&1
kubectl -n s3 logs deploy/s3 --tail=500 >"$OUT/s3.log" 2>&1
for ns in $(kubectl get ns -o name | sed 's|namespace/||' | grep '^t-'); do
  for pod in $(kubectl -n "$ns" get pods -o name 2>/dev/null); do
    kubectl -n "$ns" logs "$pod" --all-containers --tail=300 >"$OUT/$ns-${pod#pod/}.log" 2>&1
  done
done
echo "diagnostics in $OUT"
