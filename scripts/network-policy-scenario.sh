#!/usr/bin/env bash
# Enable / remove the intentionally wrong NetworkPolicy demo scenarios.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
POLICY_DIR="${ROOT}/apps/networkpolicy"

usage() {
  cat <<EOF
Usage: $(basename "$0") <enable|disable|status> <app|mesh> [--help]

  enable app    Block app :8080 Service/Route traffic in netobs-demo.
  enable mesh   Same optional scenario for netobs-demo-mesh.
  disable ...   Remove the selected deliberately incorrect policy.
  status  ...   Show the selected policy and affected pods.

These policies are a reversible NetObserv demonstration only. See Scenario G
in docs/DEMO-SCRIPT.md; do not use them as production policy templates.
EOF
}

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

scenario_file() {
  case "$1" in
    app) echo "${POLICY_DIR}/wrong-demo-app-ingress.yaml" ;;
    mesh) echo "${POLICY_DIR}/wrong-demo-mesh-app-ingress.yaml" ;;
    *) echo "Unknown scenario: $1 (expected app or mesh)" >&2; exit 1 ;;
  esac
}

scenario_namespace() {
  case "$1" in
    app) echo netobs-demo ;;
    mesh) echo netobs-demo-mesh ;;
  esac
}

cmd="${1:-}"
scenario="${2:-}"
if [[ "${cmd}" == "-h" || "${cmd}" == "--help" || -z "${cmd}" ]]; then
  usage
  exit 0
fi
[[ -n "${scenario}" ]] || { usage; exit 1; }

need oc
file="$(scenario_file "${scenario}")"
namespace="$(scenario_namespace "${scenario}")"

case "${cmd}" in
  enable)
    if ! oc get namespace "${namespace}" >/dev/null 2>&1; then
      echo "Namespace ${namespace} does not exist. Deploy the ${scenario} demo first." >&2
      exit 1
    fi
    echo "==> Enabling intentionally wrong NetworkPolicy for ${namespace}/demo-app"
    oc apply -f "${file}"
    echo "    :8080 clients should now time out; :8081/:8082 probes remain allowed."
    ;;
  disable)
    echo "==> Removing intentionally wrong NetworkPolicy for ${namespace}/demo-app"
    oc delete -f "${file}" --ignore-not-found=true
    ;;
  status)
    oc -n "${namespace}" get networkpolicy -l netobs-demo/scenario=wrong-network-policy
    echo
    oc -n "${namespace}" get pods -l app=demo-app -o wide
    ;;
  *)
    echo "Unknown command: ${cmd}" >&2
    usage
    exit 1
    ;;
esac
