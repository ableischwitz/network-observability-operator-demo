#!/usr/bin/env bash
# Generate continuous HTTP traffic against demo endpoints.
#
# Default: curl OpenShift Routes (router → Pod endpoints — not Service VIP).
# --via-service: curl ClusterIP from an in-cluster Job loop (destination kind Service).
set -euo pipefail

INTERVAL="${INTERVAL:-2}"
COUNT="${COUNT:-0}"   # 0 = forever
INSECURE="${INSECURE:--k}"
MODE="route"          # route | service | both | external
PATH_SUFFIX="/"       # path appended to route base URL

usage() {
  cat <<EOF
Usage: $(basename "$0") [--via-route|--via-service|--both|--external] [--help]

  --via-route      Hit OpenShift Routes (default). Flows: router node → Pod (hostNetwork ingress).
  --via-service    Hit Service ClusterIP from inside the cluster. Flows: dst kind Service.
  --both           Alternate / run both generators.
  --external       Hit /external on the Route (nginx proxies to access.redhat.com CSAF).
                   Generates Pod → Internet egress in NetObserv.

Env: INTERVAL (default 2), COUNT (0=forever), INSECURE (default -k for Routes).
EOF
}

for arg in "$@"; do
  case "$arg" in
    --via-route) MODE="route"; PATH_SUFFIX="/" ;;
    --via-service) MODE="service" ;;
    --both) MODE="both"; PATH_SUFFIX="/" ;;
    --external) MODE="external"; PATH_SUFFIX="/external" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $arg" >&2; usage; exit 1 ;;
  esac
done

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

need oc

hit_routes() {
  need curl
  local ROUTES=()
  local host

  if host="$(oc -n netobs-demo get route demo-app -o jsonpath='{.spec.host}' 2>/dev/null)" && [[ -n "${host}" ]]; then
    # Prefer http when Allow insecure edge is set (works for / and /external).
    ROUTES+=("route|http://${host}${PATH_SUFFIX}")
  fi
  if host="$(oc -n netobs-demo-mesh get route demo-app-mesh -o jsonpath='{.spec.host}' 2>/dev/null)" && [[ -n "${host}" ]]; then
    ROUTES+=("mesh|https://${host}${PATH_SUFFIX}")
  fi

  if [[ "${#ROUTES[@]}" -eq 0 ]]; then
    echo "No demo routes found. Deploy the sample apps first." >&2
    return 1
  fi

  echo "Hitting Routes every ${INTERVAL}s (COUNT=${COUNT:-forever}):"
  for entry in "${ROUTES[@]}"; do
    echo "  - ${entry#*|}"
  done
  if [[ "${PATH_SUFFIX}" == "/external" ]]; then
    cat <<'TIP'
NetObserv filters for /external (Pod → Internet egress):
  - Source namespace / owner: netobs-demo (or netobs-demo-mesh) / demo-app
  - Destination: external (dst_namespace N/A)
  - Quick filter "access-redhat-com" → DstSubnetLabel=EXT:access-redhat-com
  - DNS + HTTPS (443) to access.redhat.com (Akamai edge IPs)
TIP
  else
    cat <<'TIP'
NetObserv filters for this traffic:
  - Use quick filter "Demo app port" or "Node to demo app"
  - Expect Source kind=Node → Destination Pod netobs-demo/demo-app :8080
  - Do NOT use src_namespace=openshift-ingress (hostNetwork; those flows often show dst_namespace=N/A)
TIP
  fi
  echo "Ctrl-C to stop."
  echo

  local n=0
  local curl_max=10
  [[ "${PATH_SUFFIX}" == "/external" ]] && curl_max=90
  while true; do
    for entry in "${ROUTES[@]}"; do
      local label="${entry%%|*}"
      local url="${entry#*|}"
      local code body
      code="$(curl -sS ${INSECURE} -o /tmp/netobs-demo-body -w '%{http_code}' --max-time "${curl_max}" "${url}" || echo err)"
      body="$(head -c 80 /tmp/netobs-demo-body 2>/dev/null | tr '\n' ' ')"
      printf '[%s] %s → %s  %s\n' "$(date -u +%H:%M:%S)" "${label}" "${code}" "${body}"
    done
    n=$((n + 1))
    if [[ "${COUNT}" -gt 0 && "${n}" -ge "${COUNT}" ]]; then
      break
    fi
    sleep "${INTERVAL}"
  done
}

hit_service() {
  if ! oc -n netobs-demo get svc demo-app >/dev/null 2>&1; then
    echo "Service demo-app not found in netobs-demo." >&2
    return 1
  fi

  local svc_url="http://demo-app.netobs-demo.svc.cluster.local:8080/"
  echo "Hitting ClusterIP from in-cluster curl pods every ${INTERVAL}s (COUNT=${COUNT:-forever}):"
  echo "  - ${svc_url}"
  echo "Expect destination kind Service (and xlat to Pod) in NetObserv."
  echo "Ctrl-C to stop."
  echo

  local n=0
  while true; do
    local out
    # ephemeral pod; tolerate failures so the loop continues
    if out="$(oc -n netobs-demo run "netobs-svc-curl-${RANDOM}" --rm -i --restart=Never --image=quay.io/curl/curl:8.10.1 -- \
      curl -sS -o /dev/stdout -w '\nHTTP %{http_code}\n' --max-time 10 "${svc_url}" 2>/dev/null)"; then
      printf '[%s] service → %s\n' "$(date -u +%H:%M:%S)" "$(echo "${out}" | tr '\n' ' ' | head -c 120)"
    else
      printf '[%s] service → error (is the app Ready?)\n' "$(date -u +%H:%M:%S)"
    fi
    n=$((n + 1))
    if [[ "${COUNT}" -gt 0 && "${n}" -ge "${COUNT}" ]]; then
      break
    fi
    sleep "${INTERVAL}"
  done
}

case "${MODE}" in
  route|external) hit_routes ;;
  service) hit_service ;;
  both)
    # Run service curls in background via a long-lived client Deployment for less churn,
    # and Routes in the foreground.
    echo "==> Ensuring in-cluster traffic client Deployment"
    oc -n netobs-demo apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-svc-client
  labels:
    app: demo-svc-client
    app.kubernetes.io/part-of: netobs-demo
spec:
  replicas: 1
  selector:
    matchLabels:
      app: demo-svc-client
  template:
    metadata:
      labels:
        app: demo-svc-client
    spec:
      containers:
        - name: curl
          image: quay.io/curl/curl:8.10.1
          command:
            - /bin/sh
            - -c
            - |
              while true; do
                curl -sS -o /dev/null -w "svc %{http_code}\n" --max-time 5 \
                  http://demo-app.netobs-demo.svc.cluster.local:8080/ || true
                sleep 2
              done
          resources:
            requests:
              cpu: 10m
              memory: 32Mi
            limits:
              cpu: 100m
              memory: 64Mi
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
            runAsNonRoot: true
      securityContext:
        runAsNonRoot: true
        seccompProfile:
          type: RuntimeDefault
EOF
    oc -n netobs-demo rollout status deployment/demo-svc-client --timeout=120s || true
    hit_routes
    ;;
esac
