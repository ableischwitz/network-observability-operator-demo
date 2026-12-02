#!/usr/bin/env bash
# Helper wrappers around `oc netobserv packets` for the netobs-demo scenarios.
set -euo pipefail

MAX_TIME="${MAX_TIME:-2m}"
MAX_BYTES="${MAX_BYTES:-20000000}"
COPY="${COPY:-true}"

usage() {
  cat <<EOF
Usage: $(basename "$0") <list|workload|probes|ingress-node|external|mesh> [--dry-run]

  workload       TCP :8080 involving netobs-demo
  probes         TCP :8081,:8082 to netobs-demo (kubelet probes)
  ingress-node   Capture on a default IngressController node, TCP :8080
  external       TCP dport 443 from netobs-demo (GET /external egress)
  mesh           TCP :8080 involving netobs-demo-mesh
  list           Show commands without running

Env: MAX_TIME (default ${MAX_TIME}), MAX_BYTES (default ${MAX_BYTES}), COPY (default ${COPY})

Requires: oc netobserv plugin. Generate traffic in another terminal while capturing.
See docs/NETOBSERV-PACKETS.md
EOF
}

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

DRY_RUN=0
CMD="${1:-}"
shift || true
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
  esac
done

[[ -z "${CMD}" || "${CMD}" == "-h" || "${CMD}" == "--help" ]] && { usage; exit 0; }

run_or_print() {
  echo "+ $*"
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    return 0
  fi
  need oc
  if ! oc netobserv version >/dev/null 2>&1; then
    echo "oc netobserv plugin not available. Install it first (see docs/NETOBSERV-PACKETS.md)." >&2
    exit 1
  fi
  "$@"
}

common=(packets --max-time="${MAX_TIME}" --max-bytes="${MAX_BYTES}" --copy="${COPY}")

do_workload() {
  run_or_print oc netobserv "${common[@]}" \
    --protocol=TCP \
    --port=8080 \
    --regexes='SrcK8S_Namespace~^netobs-demo$|DstK8S_Namespace~^netobs-demo$'
}

do_probes() {
  run_or_print oc netobserv "${common[@]}" \
    --protocol=TCP \
    --ports=8081,8082 \
    --regexes='DstK8S_Namespace~^netobs-demo$'
}

do_ingress_node() {
  need oc
  local node
  node="$(oc -n openshift-ingress get pod \
    -l ingresscontroller.operator.openshift.io/deployment-ingresscontroller=default \
    -o jsonpath='{.items[0].spec.nodeName}' 2>/dev/null || true)"
  if [[ -z "${node}" ]]; then
    echo "Could not resolve default IngressController node." >&2
    exit 1
  fi
  echo "Router node: ${node}"
  run_or_print oc netobserv "${common[@]}" \
    --node-selector="kubernetes.io/hostname:${node}" \
    --protocol=TCP \
    --port=8080
}

do_external() {
  run_or_print oc netobserv "${common[@]}" \
    --protocol=TCP \
    --dport=443 \
    --regexes='SrcK8S_Namespace~^netobs-demo$'
}

do_mesh() {
  run_or_print oc netobserv "${common[@]}" \
    --protocol=TCP \
    --port=8080 \
    --regexes='SrcK8S_Namespace~^netobs-demo-mesh$|DstK8S_Namespace~^netobs-demo-mesh$'
}

case "${CMD}" in
  list)
    DRY_RUN=1
    echo "# workload"; do_workload
    echo "# probes"; do_probes
    echo "# ingress-node (node resolved when not --dry-run / list)"
    echo "+ oc netobserv packets --node-selector=kubernetes.io/hostname:<router-node> --protocol=TCP --port=8080 --max-time=${MAX_TIME} --max-bytes=${MAX_BYTES} --copy=${COPY}"
    echo "# external"; do_external
    echo "# mesh"; do_mesh
    ;;
  workload) do_workload ;;
  probes) do_probes ;;
  ingress-node) do_ingress_node ;;
  external) do_external ;;
  mesh) do_mesh ;;
  *) usage; exit 1 ;;
esac
