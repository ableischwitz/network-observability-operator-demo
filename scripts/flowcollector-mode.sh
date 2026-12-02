#!/usr/bin/env bash
# Switch FlowCollector/cluster between global collection and slices/AllowList mode.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() {
  cat <<EOF
Usage: $(basename "$0") <global|slices|status> [--help]

  global   Collect all namespaces (slicesConfig.enable=false).
           Applies: netobserv/10-flowcollector.yaml

  slices   Collect only namespaces with an active FlowCollectorSlice
           (or namespacesAllowList entries). Applies:
           netobserv/slices/10-flowcollector-allowlist.yaml
           Situation slices are NOT auto-enabled — use scripts/slice.sh.

  status   Show current slicesConfig on FlowCollector/cluster.
EOF
}

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

need oc

cmd="${1:-}"
case "${cmd}" in
  -h|--help|"") usage; exit 0 ;;
  global)
    echo "==> Switching FlowCollector to GLOBAL mode"
    oc apply -f "${ROOT}/netobserv/10-flowcollector.yaml"
    ;;
  slices)
    if ! oc get crd flowcollectorslices.flows.netobserv.io >/dev/null 2>&1; then
      echo "FlowCollectorSlice CRD not found. Upgrade Network Observability Operator (slices need ~1.11+)." >&2
      exit 1
    fi
    echo "==> Switching FlowCollector to SLICES / AllowList mode"
    oc apply -f "${ROOT}/netobserv/slices/10-flowcollector-allowlist.yaml"
    echo
    echo "No application flows will be stored until you enable a situation:"
    echo "  ./scripts/slice.sh list"
    echo "  ./scripts/slice.sh enable demo-app"
    ;;
  status)
    if ! oc get flowcollector cluster >/dev/null 2>&1; then
      echo "FlowCollector/cluster not found."
      exit 1
    fi
    echo "FlowCollector/cluster slicesConfig:"
    oc get flowcollector cluster -o jsonpath='{.spec.processor.slicesConfig}' 2>/dev/null | sed 's/^/  /' || true
    echo
    mode_label="$(oc get flowcollector cluster -o jsonpath='{.metadata.labels.netobs-demo/mode}' 2>/dev/null || true)"
    echo "Label netobs-demo/mode: ${mode_label:-<none> (treat as global)}"
    echo
    echo "Active FlowCollectorSlices:"
    oc get flowcollectorslice -A -l app.kubernetes.io/part-of=netobs-demo 2>/dev/null \
      || oc get flowcollectorslice -A 2>/dev/null \
      || echo "  (none / CRD missing)"
    ;;
  *)
    echo "Unknown command: ${cmd}" >&2
    usage
    exit 1
    ;;
esac
