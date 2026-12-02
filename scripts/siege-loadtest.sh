#!/usr/bin/env bash
# Load-test the rate-limited OpenShift Route with siege.
#
# Demonstrates:
#   connections  — HAProxy concurrent-tcp / rate-http / pod-concurrent-connections
#   bandwidth    — OVN pod egress/ingress caps via /bulk (2 MiB payload)
set -euo pipefail

INTERVAL_HINT=2
CONCURRENCY="${CONCURRENCY:-25}"
DURATION="${DURATION:-30S}"
MODE="connections"   # connections | bandwidth | both
URL_OVERRIDE=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [--connections|--bandwidth|--both] [options]

  Hits the netobs-demo Route with siege to exceed configured Route/pod limits.

  --connections   High concurrency against /  (default). Expect refused /
                  failed transactions once HAProxy stick-table limits apply
                  (concurrent-tcp=5, rate-http=20/10s, pod maxconn=5).
  --bandwidth     Concurrent GETs of /bulk (2 MiB). Expect throughput near
                  the pod kubernetes.io/egress-bandwidth cap (~1 Mbit/s).
  --both          Run connections test, then bandwidth test.

Options:
  -c, --concurrent N   Siege concurrency (default: ${CONCURRENCY})
  -t, --time NUMm      Siege duration, e.g. 30S / 1M (default: ${DURATION})
  -u, --url URL        Override target base URL (default: demo-app Route)
  -h, --help           This help

Env: CONCURRENCY, DURATION

Configured limits (apps/route + Deployment annotations):
  Route  concurrent-tcp=5  rate-tcp=10/3s  rate-http=20/10s  pod-concurrent-connections=5
  Pod    ingress/egress bandwidth = 1M
EOF
}

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "Missing required command: $1" >&2; exit 1; }
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --connections) MODE="connections"; shift ;;
    --bandwidth) MODE="bandwidth"; shift ;;
    --both) MODE="both"; shift ;;
    -c|--concurrent) CONCURRENCY="$2"; shift 2 ;;
    -t|--time) DURATION="$2"; shift 2 ;;
    -u|--url) URL_OVERRIDE="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage; exit 1 ;;
  esac
done

need siege
need oc

resolve_base_url() {
  if [[ -n "${URL_OVERRIDE}" ]]; then
    echo "${URL_OVERRIDE%/}"
    return
  fi
  local host
  host="$(oc -n netobs-demo get route demo-app -o jsonpath='{.spec.host}' 2>/dev/null || true)"
  if [[ -z "${host}" ]]; then
    echo "Route demo-app not found in netobs-demo. Deploy apps first." >&2
    exit 1
  fi
  # Prefer HTTP: Route uses insecureEdgeTerminationPolicy=Allow for siege without router CA trust.
  echo "http://${host}"
}

print_limits() {
  echo "Route rate-limit annotations:"
  oc -n netobs-demo get route demo-app -o yaml 2>/dev/null | grep -E 'rate-limit|pod-concurrent|balance' || true
  echo
  echo "Pod bandwidth annotations (Deployment template):"
  oc -n netobs-demo get deploy demo-app -o yaml 2>/dev/null | grep bandwidth || true
  echo
}

run_siege() {
  local label="$1"
  local target="$2"
  local conf log
  conf="$(mktemp /tmp/netobs-siege-XXXXXX.rc)"
  # Always log under the caller's CWD — system default /var/log/siege.log is not writable.
  log="${PWD}/siege-${label}.log"
  # Isolate from ~/.siege/siege.conf / packaged defaults that point at /var/log/siege.log
  cat >"${conf}" <<EOF
verbose = false
quiet = false
show-logfile = true
logging = true
logfile = ${log}
protocol = HTTP/1.1
chunked = true
keepalive = false
concurrent = ${CONCURRENCY}
benchmark = true
EOF

  echo "========== ${label} =========="
  echo "Target:      ${target}"
  echo "Concurrent:  ${CONCURRENCY}"
  echo "Duration:    ${DURATION}"
  echo "Log file:    ${log}"
  echo "NetObserv tip: watch Demo app port / Node→demo filters + PacketDrop / RTT panels while this runs."
  echo

  # --no-parser: do not scrape HTML links; --no-follow: stay on the URL we give
  # -l: force logfile path (overrides packaged /var/log/siege.log)
  set +e
  siege -R "${conf}" -c "${CONCURRENCY}" -t "${DURATION}" -b --no-parser --no-follow \
    -l "${log}" \
    -H "Connection: close" \
    -m "netobs-demo ${label}" \
    "${target}"
  local rc=$?
  set -e
  rm -f "${conf}"
  echo
  echo "siege exit code: ${rc} (non-zero is expected when connection limits reject traffic)"
  echo "Log written to: ${log}"
  echo
  return 0
}

BASE="$(resolve_base_url)"
echo "Using base URL: ${BASE}"
echo
print_limits

case "${MODE}" in
  connections)
    run_siege "connections" "${BASE}/"
    echo "Expect: many failed/refused transactions once concurrent-tcp / rate-http caps are hit."
    ;;
  bandwidth)
    run_siege "bandwidth" "${BASE}/bulk"
    echo "Expect: successful transfers but low Throughput (MB/sec) near ~1 Mbit/s pod egress."
    ;;
  both)
    run_siege "connections" "${BASE}/"
    sleep "${INTERVAL_HINT}"
    run_siege "bandwidth" "${BASE}/bulk"
    ;;
esac

echo "Done. Correlate failures / slow bulk transfers in Observe → Network Traffic (drops, RTT, Node→demo)."
