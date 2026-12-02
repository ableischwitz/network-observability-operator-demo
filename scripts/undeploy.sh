#!/usr/bin/env bash
# Tear down NetObserv demo resources.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMOVE_FLOWCOLLECTOR=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [--flowcollector] [--help]

  Removes sample apps, FlowMetrics, and (optionally) the FlowCollector + netobserv ns.

  --flowcollector   Also delete FlowCollector/cluster and the netobserv namespace
                    (removes demo Loki and NetObserv runtime components).
EOF
}

for arg in "$@"; do
  case "$arg" in
    --flowcollector) REMOVE_FLOWCOLLECTOR=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; usage; exit 1 ;;
  esac
done

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

need oc

echo "==> Removing Service Mesh sample (if present)"
echo "==> Removing optional wrong NetworkPolicy scenarios (if enabled)"
oc delete -f "${ROOT}/apps/networkpolicy/" --ignore-not-found=true 2>/dev/null || true
oc delete -f "${ROOT}/apps/servicemesh/" --ignore-not-found=true 2>/dev/null || true
oc delete namespace netobs-demo-mesh --ignore-not-found=true

echo "==> Removing Route sample"
oc -n netobs-demo delete deployment demo-svc-client --ignore-not-found=true 2>/dev/null || true
oc delete -f "${ROOT}/apps/route/" --ignore-not-found=true 2>/dev/null || true
oc delete -f "${ROOT}/apps/base/" --ignore-not-found=true 2>/dev/null || true
oc delete namespace netobs-demo --ignore-not-found=true

echo "==> Removing FlowMetrics"
oc delete -f "${ROOT}/netobserv/flowmetrics/" --ignore-not-found=true 2>/dev/null || true

echo "==> Removing demo FlowCollectorSlices (situations)"
oc delete -f "${ROOT}/netobserv/slices/situations/" --ignore-not-found=true 2>/dev/null || true
oc delete flowcollectorslice -A -l app.kubernetes.io/part-of=netobs-demo --ignore-not-found=true 2>/dev/null || true

if [[ "${REMOVE_FLOWCOLLECTOR}" -eq 1 ]]; then
  echo "==> Removing FlowCollector and netobserv namespace"
  oc delete -f "${ROOT}/netobserv/slices/10-flowcollector-allowlist.yaml" --ignore-not-found=true 2>/dev/null || true
  oc delete -f "${ROOT}/netobserv/10-flowcollector.yaml" --ignore-not-found=true 2>/dev/null || true
  # Give the operator a moment to clean owned resources before ns delete
  sleep 5
  oc delete namespace netobserv --ignore-not-found=true
else
  echo "==> Leaving FlowCollector/cluster and netobserv namespace in place"
  echo "    Re-run with --flowcollector to remove them."
fi

echo "==> Undeploy complete"
