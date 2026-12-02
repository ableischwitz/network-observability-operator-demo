#!/usr/bin/env bash
# Enable / disable pre-defined FlowCollectorSlice "situations".
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SITUATIONS_DIR="${ROOT}/netobserv/slices/situations"

usage() {
  cat <<EOF
Usage: $(basename "$0") <list|enable|disable|status> [situation] [--help]

  list                 Show available situation manifests (and which are active).
  enable  <situation>  Apply situations/<situation>.yaml
  disable <situation>  Delete the FlowCollectorSlice from that manifest
  status  [situation]  Show slice status (all demo slices, or one situation)

Situations are opt-in collection scopes for AllowList mode.
Switch the FlowCollector first: ./scripts/flowcollector-mode.sh slices

Built-in situations:
  demo-app       netobs-demo (Route app + probes)
  demo-mesh      netobs-demo-mesh (OSSM path)
  ingress-edge   openshift-ingress (edge namespace; cluster-admin)
EOF
}

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

need oc

situation_file() {
  local name="$1"
  local f="${SITUATIONS_DIR}/${name}.yaml"
  if [[ ! -f "${f}" ]]; then
    echo "Unknown situation '${name}'. Available:" >&2
    list_situations >&2
    exit 1
  fi
  if [[ "${name}" == *.template || "${f}" == *.template.yaml ]]; then
    echo "Refusing to apply template '${name}'. Copy and customize first." >&2
    exit 1
  fi
  echo "${f}"
}

list_situations() {
  local f base active ns sname
  shopt -s nullglob
  for f in "${SITUATIONS_DIR}"/*.yaml; do
    base="$(basename "${f}" .yaml)"
    [[ "${base}" == *.template ]] && continue
    [[ "${base}" == *".template" ]] && continue
    ns="$(awk '/^[[:space:]]*namespace:/{print $2; exit}' "${f}")"
    sname="$(awk '/^[[:space:]]*name:/{print $2; exit}' "${f}")"
    active="inactive"
    if [[ -n "${ns}" && -n "${sname}" ]] && oc -n "${ns}" get flowcollectorslice "${sname}" >/dev/null 2>&1; then
      active="ACTIVE"
    fi
    printf "  %-16s  %-10s  %s/%s\n" "${base}" "${active}" "${ns}" "${sname}"
  done
}

cmd="${1:-}"
sit="${2:-}"

case "${cmd}" in
  -h|--help|"") usage; exit 0 ;;
  list)
    echo "Situations in ${SITUATIONS_DIR}:"
    list_situations
    echo
    echo "FlowCollector mode:"
    "${ROOT}/scripts/flowcollector-mode.sh" status 2>/dev/null | head -n 5 || true
    ;;
  enable)
    [[ -n "${sit}" ]] || { usage; exit 1; }
    if ! oc get crd flowcollectorslices.flows.netobserv.io >/dev/null 2>&1; then
      echo "FlowCollectorSlice CRD not found." >&2
      exit 1
    fi
    f="$(situation_file "${sit}")"
    echo "==> Enabling situation '${sit}' (${f})"
    oc apply -f "${f}"
    ns="$(awk '/^[[:space:]]*namespace:/{print $2; exit}' "${f}")"
    sname="$(awk '/^[[:space:]]*name:/{print $2; exit}' "${f}")"
    echo "    Waiting for slice status (best effort)..."
    sleep 2
    oc -n "${ns}" get flowcollectorslice "${sname}" -o wide 2>/dev/null || true
    ;;
  disable)
    [[ -n "${sit}" ]] || { usage; exit 1; }
    f="$(situation_file "${sit}")"
    echo "==> Disabling situation '${sit}'"
    oc delete -f "${f}" --ignore-not-found=true
    ;;
  status)
    if [[ -n "${sit}" ]]; then
      f="$(situation_file "${sit}")"
      ns="$(awk '/^[[:space:]]*namespace:/{print $2; exit}' "${f}")"
      sname="$(awk '/^[[:space:]]*name:/{print $2; exit}' "${f}")"
      oc -n "${ns}" get flowcollectorslice "${sname}" -o yaml
    else
      oc get flowcollectorslice -A -l app.kubernetes.io/part-of=netobs-demo -o wide 2>/dev/null \
        || oc get flowcollectorslice -A -o wide
    fi
    ;;
  *)
    echo "Unknown command: ${cmd}" >&2
    usage
    exit 1
    ;;
esac
