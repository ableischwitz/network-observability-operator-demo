# Network Observability Demo

Customer-facing demo for the OpenShift **Network Observability** operator: investigate traffic from ingress to pod, including **kubelet liveness/readiness probes**, with **OpenShift Route** and optional **Service Mesh 3.x** paths.

The Network Observability Operator is assumed **already installed**. This repo deploys:

- `FlowCollector` (eBPF features + **demo Loki**) — **global** or **slices/AllowList** mode
- Pre-defined **FlowCollectorSlice** “situations” you enable only when needed ([docs/SLICES.md](docs/SLICES.md))
- `FlowMetric` resources + **NetObserv / Demo** dashboard charts
- Sample app with distinct probe ports (`8081` / `8082`)
- Optional OSSM 3 mesh variant

## Prerequisites

| Requirement | Notes |
|-------------|--------|
| Network Observability Operator | CRDs `flowcollectors.flows.netobserv.io`, `flowmetrics.flows.netobserv.io` |
| `oc` CLI + cluster-admin (or equivalent) | Privileged eBPF + PacketDrop |
| Optional: OSSM **3.x** (Sail) | Only for `./scripts/deploy.sh --with-mesh` |

### Service Mesh 2 vs 3

| Version | How apps join the mesh |
|---------|------------------------|
| **OSSM 3.x** (this demo) | Namespace label `istio-injection=enabled` or `istio.io/rev=<revision>`. No `ServiceMeshMemberRoll`. |
| OSSM 2.x (legacy) | `ServiceMeshMemberRoll` / `ServiceMeshMember` + SMCP. Not automated here. |

## Quick start

```bash
# Route path only (global flow collection)
./scripts/deploy.sh

# Route + OSSM 3 mesh path
./scripts/deploy.sh --with-mesh

# Same apps, but FlowCollector in AllowList mode (no flows until a situation slice is enabled)
./scripts/deploy.sh --slices-mode
./scripts/slice.sh enable demo-app

# Generate continuous traffic
./scripts/generate-traffic.sh

# Siege load test against Route connection limits + pod bandwidth caps
./scripts/siege-loadtest.sh --both

# Optional: deliberately apply a wrong NetworkPolicy (blocks app :8080 only)
./scripts/network-policy-scenario.sh enable app
# Observe the failure, then remove it
./scripts/network-policy-scenario.sh disable app
```

Then follow **[docs/DEMO-SCRIPT.md](docs/DEMO-SCRIPT.md)** for the investigation scenarios (including siege / limits).  
For selective / situation-based collection, see **[docs/SLICES.md](docs/SLICES.md)**.  
For on-demand pcaps with **`oc netobserv packets`**, see **[docs/NETOBSERV-PACKETS.md](docs/NETOBSERV-PACKETS.md)** (`./scripts/netobserv-packets.sh`).

## What gets deployed

```
netobserv/                  FlowCollector + FlowMetrics (namespace: netobserv)
apps/base + apps/route/     netobs-demo — nginx + probes + OpenShift Route
apps/servicemesh/           netobs-demo-mesh — same app + Istio Gateway/VS + Route to gateway
```

### Sample app ports

| Port | Purpose |
|------|---------|
| 8080 | Application HTTP (`/`, `/bulk`, `/external`) |
| 8081 | Liveness (`/livez`) |
| 8082 | Readiness (`/readyz`) |

`GET /external` proxies to the Red Hat CSAF feed (`access.redhat.com`) so NetObserv can show **Pod → Internet** egress (`./scripts/generate-traffic.sh --external`).

Distinct probe ports make kubelet probe flows easy to filter in Observe → Network Traffic.

### Route connection + pod bandwidth limits

| Control | Value | Purpose |
|---------|-------|---------|
| `rate-limit-connections.concurrent-tcp` | `5` | Cap concurrent TCP per client IP (HAProxy) |
| `rate-limit-connections.rate-http` | `20` / 10s | Cap HTTP request rate per client IP |
| `pod-concurrent-connections` | `5` | Cap router→pod connections |
| `kubernetes.io/egress-bandwidth` | `1M` | OVN pod egress shaping (siege `/bulk`) |

Load test with siege (already required on the demo host):

```bash
./scripts/siege-loadtest.sh --connections   # exceed HAProxy connection/request caps
./scripts/siege-loadtest.sh --bandwidth     # measure capped throughput on /bulk
```

### FlowCollector demo settings

- `sampling: 1` — capture all packets (demo accuracy; raise for production)
- `privileged: true` — required for **PacketDrop**
- Features: `PacketTranslation`, `FlowRTT`, `PacketDrop`, `DNSTracking`
- Loki: `installDemoLoki: true` (not for production)

### FlowMetrics / dashboard

Custom metrics land under **Observe → Dashboards → NetObserv / Demo**:

- **Probes** — bytes/flows/RTT on ports 8081–8082
- **Ingress to Service** — traffic to demo Services (+ router-sourced)
- **Ingress to Pod** — app-port ingress to pods
- **External** — external ingress related to the demo
- **Latency** — TCP RTT histograms

## Investigation scenarios (summary)

1. **Probes** — filter destination ports 8081/8082; source is the node (kubelet).
2. **Ingress (Route)** — filter **Demo app port** or **Node to demo app** (`dst_namespace=netobs-demo`, port `8080`). Ingress is `hostNetwork`, so backends look like **Node → Pod**, not `src_namespace=openshift-ingress` (those rows often have `dst_namespace=N/A` = external).
3. **Service VIP / xlat** — `./scripts/generate-traffic.sh --via-service`, then destination kind Service + **Xlat** columns.

## Teardown

```bash
# Keep FlowCollector; remove apps + FlowMetrics
./scripts/undeploy.sh

# Also remove FlowCollector + netobserv namespace (demo Loki)
./scripts/undeploy.sh --flowcollector
```

## Layout

```
├── README.md
├── docs/DEMO-SCRIPT.md
├── docs/NETOBSERV-PACKETS.md
├── docs/SLICES.md
├── netobserv/
│   ├── 00-namespace.yaml
│   ├── 10-flowcollector.yaml          # global collection
│   ├── flowmetrics/
│   └── slices/
│       ├── 10-flowcollector-allowlist.yaml
│       └── situations/                # opt-in FlowCollectorSlice CRs
├── apps/
│   ├── base/
│   ├── networkpolicy/                 # opt-in wrong-policy scenarios
│   ├── route/
│   └── servicemesh/
└── scripts/
    ├── deploy.sh
    ├── undeploy.sh
    ├── generate-traffic.sh
    ├── siege-loadtest.sh              # siege vs Route/pod limits
    ├── netobserv-packets.sh           # oc netobserv packets recipes
    ├── flowcollector-mode.sh          # global | slices
    ├── slice.sh                       # enable | disable situations
    └── network-policy-scenario.sh      # reversible wrong-policy demo
```




## Mesh injection troubleshooting

### `istiod-ca-cert` / `istio-ca-root-cert` missing

Pods stuck in `ContainerCreating` with:

`MountVolume.SetUp failed for volume "istiod-ca-cert" : configmap "istio-ca-root-cert" not found`

means istiod has not published the mesh root CA into the data-plane namespace (wrong revision label, `discoverySelectors` mismatch, or a race).

`deploy.sh --with-mesh` now:

1. Creates the namespace first  
2. Aligns injection labels (`istio-injection=enabled` or `istio.io/rev=…`)  
3. Waits for `istio-ca-root-cert` (copies from the control-plane namespace if istiod does not create it)  
4. Deploys workloads only after the ConfigMap exists  

Manual recovery on an already-broken deploy:

```bash
# Re-run mesh deploy (re-applies ns, CA cert, workloads), or copy the CA ConfigMap:
SRC=$(oc get pods -A -l app=istiod -o jsonpath='{.items[0].metadata.namespace}')
oc -n "$SRC" get cm istio-ca-root-cert -o yaml \
  | sed -e "s/namespace: ${SRC}/namespace: netobs-demo-mesh/" \
        -e '/resourceVersion:/d' -e '/uid:/d' -e '/creationTimestamp:/d' \
  | oc apply -f -
oc -n netobs-demo-mesh rollout restart deployment/demo-app deployment/demo-ingressgateway
```

### Revision / discovery labels

```bash
oc get istiorevision -A
oc get istiorevisiontag -A
oc get istio -A -o yaml | grep -A20 discoverySelectors

# Default tag / revision named default:
oc label namespace netobs-demo-mesh istio-injection=enabled --overwrite

# Named revision (remove istio-injection first):
oc label namespace netobs-demo-mesh istio-injection- istio.io/rev=<revision> --overwrite

# Required when Istio uses discoverySelectors matchLabels istio-discovery: enabled
# (without this, istio-ca-root-cert is never created in the namespace):
oc label namespace netobs-demo-mesh istio-discovery=enabled --overwrite

oc -n netobs-demo-mesh rollout restart deployment/demo-app deployment/demo-ingressgateway
```
