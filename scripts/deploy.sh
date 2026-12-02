#!/usr/bin/env bash
# Deploy NetObserv demo: FlowCollector + FlowMetrics + sample app (Route path).
# Optional: --with-mesh for OSSM 3.x path.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WITH_MESH=0
SLICES_MODE=0
WAIT_TIMEOUT="${WAIT_TIMEOUT:-300s}"

usage() {
  cat <<EOF
Usage: $(basename "$0") [--with-mesh] [--slices-mode] [--help]

  Deploys FlowCollector (demo Loki), FlowMetrics, and the Route-based sample app.
  --with-mesh     Also deploy the OSSM 3.x Service Mesh sample path (requires Istio control plane).
  --slices-mode   Use AllowList FlowCollector (no flows until ./scripts/slice.sh enable …).
                  See docs/SLICES.md. Default is global collection.
EOF
}

for arg in "$@"; do
  case "$arg" in
    --with-mesh) WITH_MESH=1 ;;
    --slices-mode) SLICES_MODE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; usage; exit 1 ;;
  esac
done

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

# Sidecars mount volume istiod-ca-cert from ConfigMap istio-ca-root-cert.
# Wait for istiod to create it; if not, copy from a control-plane namespace.
ensure_istio_ca_root_cert() {
  local target_ns="$1"
  local wait_secs="${2:-90}"
  local src_ns="" ns

  if oc -n "${target_ns}" get configmap istio-ca-root-cert >/dev/null 2>&1; then
    echo "    istio-ca-root-cert already present in ${target_ns}"
    return 0
  fi

  echo "    Waiting up to ${wait_secs}s for istiod to create istio-ca-root-cert in ${target_ns}..."
  local deadline=$((SECONDS + wait_secs))
  while (( SECONDS < deadline )); do
    if oc -n "${target_ns}" get configmap istio-ca-root-cert >/dev/null 2>&1; then
      echo "    istio-ca-root-cert appeared in ${target_ns}"
      return 0
    fi
    sleep 2
  done

  echo "    Still missing — copying from a control-plane namespace..."
  while IFS= read -r ns; do
    [[ -z "${ns}" || "${ns}" == "${target_ns}" ]] && continue
    src_ns="${ns}"
    break
  done < <(oc get configmap -A -o jsonpath='{range .items[?(@.metadata.name=="istio-ca-root-cert")]}{.metadata.namespace}{"\n"}{end}' 2>/dev/null || true)

  if [[ -z "${src_ns}" ]]; then
    src_ns="$(oc get pods -A -l app=istiod -o jsonpath='{.items[0].metadata.namespace}' 2>/dev/null || true)"
  fi

  if [[ -z "${src_ns}" ]] || ! oc -n "${src_ns}" get configmap istio-ca-root-cert >/dev/null 2>&1; then
    cat <<EOF >&2
ERROR: Could not find istio-ca-root-cert for ${target_ns}.
Check Istio revision labels / discoverySelectors (see README mesh troubleshooting).
  oc get istio,istiorevision,istiorevisiontag -A
EOF
    return 1
  fi

  echo "    Copying istio-ca-root-cert from ${src_ns} → ${target_ns}"
  oc -n "${src_ns}" get configmap istio-ca-root-cert -o yaml \
    | sed -e "s/namespace: ${src_ns}/namespace: ${target_ns}/" \
          -e '/resourceVersion:/d' \
          -e '/uid:/d' \
          -e '/creationTimestamp:/d' \
          -e '/generation:/d' \
    | oc apply -f -
}

need oc

echo "==> Checking Network Observability Operator CRDs"
if ! oc get crd flowcollectors.flows.netobserv.io >/dev/null 2>&1; then
  echo "FlowCollector CRD not found. Install the Network Observability Operator first." >&2
  exit 1
fi

echo "==> Applying netobserv namespace + FlowCollector"
oc apply -f "${ROOT}/netobserv/00-namespace.yaml"
if [[ "${SLICES_MODE}" -eq 1 ]]; then
  if ! oc get crd flowcollectorslices.flows.netobserv.io >/dev/null 2>&1; then
    echo "FlowCollectorSlice CRD not found (need NetObserv ~1.11+). Falling back to global mode." >&2
    oc apply -f "${ROOT}/netobserv/10-flowcollector.yaml"
  else
    oc apply -f "${ROOT}/netobserv/slices/10-flowcollector-allowlist.yaml"
    echo "    Slices/AllowList mode: enable situations with ./scripts/slice.sh enable demo-app"
  fi
else
  oc apply -f "${ROOT}/netobserv/10-flowcollector.yaml"
fi

echo "==> Waiting for FlowCollector status (up to ${WAIT_TIMEOUT})"
# Conditions vary by operator version; wait for FLP / agent pods as a practical signal.
if ! oc wait --for=condition=Ready flowcollector/cluster --timeout="${WAIT_TIMEOUT}" 2>/dev/null; then
  echo "    FlowCollector Ready condition not reported; waiting for flowlogs-pipeline pods..."
  oc -n netobserv wait --for=condition=Available deployment -l app=flowlogs-pipeline --timeout="${WAIT_TIMEOUT}" 2>/dev/null \
    || oc -n netobserv wait --for=jsonpath='{.status.readyReplicas}'=1 deployment -l app=flowlogs-pipeline --timeout="${WAIT_TIMEOUT}" 2>/dev/null \
    || echo "    WARNING: could not confirm flowlogs-pipeline readiness; continuing"
fi

echo "==> Applying FlowMetrics"
oc apply -f "${ROOT}/netobserv/flowmetrics/"

echo "==> Deploying Route sample app (netobs-demo)"
oc apply -f "${ROOT}/apps/base/"
oc apply -f "${ROOT}/apps/route/"
oc -n netobs-demo rollout status deployment/demo-app --timeout="${WAIT_TIMEOUT}"

if [[ "${WITH_MESH}" -eq 1 ]]; then
  echo "==> Checking OSSM 3.x control plane"
  if oc get crd istios.sailoperator.io >/dev/null 2>&1 || oc get istiorevision -A >/dev/null 2>&1; then
    echo "    Detected Sail/OSSM 3 APIs"
  elif oc get crd servicemeshmemberrolls.maistra.io >/dev/null 2>&1; then
    cat <<EOF >&2
ERROR: Only OSSM 2.x (ServiceMeshMemberRoll) detected.
This demo targets OSSM 3.x (namespace labels: istio-injection=enabled).
Install OSSM 3 / Sail, or join an OSSM 2 mesh manually (legacy) — see README.
EOF
    exit 1
  else
    echo "WARNING: No Istio/OSSM CRDs found. Mesh manifests will apply but sidecars will not inject." >&2
  fi

  if oc get istiorevision -A >/dev/null 2>&1; then
    echo "    Available IstioRevisions:"
    oc get istiorevision -A || true
  fi

  # discoverySelectors gate which namespaces istiod watches and where it writes
  # istio-ca-root-cert. Our namespace includes istio-discovery=enabled for the common
  # matchLabels: istio-discovery: enabled pattern; warn if the cluster uses something else.
  if oc get istio -A -o yaml 2>/dev/null | grep -q discoverySelectors; then
    echo "    Istio discoverySelectors detected (demo ns uses istio-discovery=enabled)."
    oc get istio -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}:{"\n"}{.spec.values.meshConfig.discoverySelectors}{"\n"}{end}' 2>/dev/null || true
  fi

  echo "==> Creating mesh namespace (before workloads)"
  oc apply -f "${ROOT}/apps/servicemesh/00-namespace.yaml"
  # Ensure discovery label is present even if the ns already existed without it.
  oc label namespace netobs-demo-mesh istio-discovery=enabled --overwrite

  # Prefer istio.io/rev when there is no default IstioRevisionTag (common with RevisionBased upgrades).
  if ! oc get istiorevisiontag default >/dev/null 2>&1; then
    rev=""
    if oc get istiorevision -A >/dev/null 2>&1; then
      rev="$(oc get istiorevision -A -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
    fi
    if [[ -n "${rev}" ]]; then
      echo "    No IstioRevisionTag/default — labeling netobs-demo-mesh with istio.io/rev=${rev}"
      oc label namespace netobs-demo-mesh istio-injection- "istio.io/rev=${rev}" --overwrite
    fi
  fi

  echo "==> Ensuring istio-ca-root-cert in netobs-demo-mesh"
  if ! ensure_istio_ca_root_cert netobs-demo-mesh 90; then
    echo "ERROR: istio-ca-root-cert missing; aborting mesh deploy. See README mesh troubleshooting." >&2
    exit 1
  fi

  echo "==> Deploying Service Mesh sample app (netobs-demo-mesh)"
  # Apply remaining manifests (skip namespace already applied)
  for f in "${ROOT}/apps/servicemesh/"*.yaml; do
    [[ "$(basename "${f}")" == "00-namespace.yaml" ]] && continue
    oc apply -f "${f}"
  done

  oc -n netobs-demo-mesh rollout status deployment/demo-app --timeout="${WAIT_TIMEOUT}" || true
  oc -n netobs-demo-mesh rollout status deployment/demo-ingressgateway --timeout="${WAIT_TIMEOUT}" || true

  # Confirm sidecar injection (regular container or native sidecar init container).
  injected="$(oc -n netobs-demo-mesh get pods -l app=demo-app -o jsonpath='{range .items[*]}{.metadata.name}{" containers="}{.spec.containers[*].name}{" init="}{.spec.initContainers[*].name}{"\n"}{end}' 2>/dev/null || true)"
  if grep -q 'istio-proxy' <<<"${injected}"; then
    if grep -q 'init=.*istio-proxy' <<<"${injected}" && ! grep -q 'containers=.*istio-proxy' <<<"${injected}"; then
      echo "    istio-proxy present as init/native sidecar on demo-app pods (expected on newer Istio)."
    else
      echo "    istio-proxy sidecar present on demo-app pods."
    fi
  else
    echo "WARNING: istio-proxy not found in containers or initContainers on demo-app pods." >&2
    echo "         Ensure istio-injection=enabled matches your default IstioRevisionTag," >&2
    echo "         or relabel with: oc label ns netobs-demo-mesh istio.io/rev=<revision> istio-injection-" >&2
  fi

  if ! oc -n netobs-demo-mesh get configmap istio-ca-root-cert >/dev/null 2>&1; then
    echo "WARNING: istio-ca-root-cert disappeared; pods may fail MountVolume for istiod-ca-cert." >&2
  fi
fi

echo
echo "==> Deploy complete"
echo "Route app URL:"
oc -n netobs-demo get route demo-app -o jsonpath='https://{.spec.host}{"\n"}' 2>/dev/null || true
if [[ "${WITH_MESH}" -eq 1 ]]; then
  echo "Mesh app URL:"
  oc -n netobs-demo-mesh get route demo-app-mesh -o jsonpath='https://{.spec.host}{"\n"}' 2>/dev/null || true
fi
echo
echo "Next: generate traffic with scripts/generate-traffic.sh"
echo "Demo walkthrough: docs/DEMO-SCRIPT.md"
