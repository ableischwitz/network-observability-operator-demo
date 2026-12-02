# NetObserv Demo Script (~15–20 minutes)

Customer context: intermittent **liveness/readiness probe failures**. Need to see whether traffic problems sit at the **edge (external / router / mesh)**, at **OVN / Service VIP**, or on the **node→pod probe path**.

Assumes `scripts/deploy.sh` (and optionally `--with-mesh`) has completed and `scripts/generate-traffic.sh` is running.

---

## Setup checklist (2 min)

1. OpenShift Console → **Observe → Network Traffic**
2. Confirm quick filters appear: **Demo apps**, **Probe ports**, **Demo app port**, **Node to demo app**, **Services network**, …
3. Open a second tab: **Observe → Dashboards → NetObserv / Demo**
4. Keep a terminal with:
   - `oc -n netobs-demo get pods -o wide`
   - `oc -n netobs-demo describe pod -l app=demo-app | grep -A6 -E 'Liveness|Readiness|Events'`
   - `oc -n openshift-ingress get pods -o wide` (note `hostNetwork` / node IPs)

Ports used by the sample app:

| Port | Role |
|------|------|
| 8080 | Application |
| 8081 | Liveness (`/livez`) |
| 8082 | Readiness (`/readyz`) |

**OpenShift Route enrichment facts (why filters “fail”):**

1. HAProxy resolves **Endpoints** and dials **Pod IPs** (not the Service ClusterIP).
2. Ingress controller pods are typically **`hostNetwork: true`**. NetObserv then enriches the router side as kind **Node** (no namespace), not as a Pod in `openshift-ingress`.
3. Filtering `Source namespace = openshift-ingress` often shows router ↔ **external** peers (`Destination namespace = N/A`). Adding `dst_namespace=netobs-demo` correctly returns **no rows** for those flows — they were never the Route backends.
4. Route backends show up as **Node → Pod** (`dst_namespace=netobs-demo`, `dst_port=8080`, `dst_owner_name=demo-app`).

---

## Scenario A — Investigate probe traffic (5 min)

**Story:** “Are probes even reaching the pod? From which node? Is latency climbing on probe ports?”

1. Network Traffic → select quick filter **Probe ports** (or set `Destination port` = `8081`, `8082`).
2. Narrow with **Demo apps** / namespace `netobs-demo` (and `netobs-demo-mesh` if deployed).
3. In **Traffic flows**, show columns: Source (node/host), Destination Pod, Destination port, Bytes, Packets, Dropped (if PacketDrop enabled), RTT.
4. Expected pattern:
   - **Source**: worker node / host (kubelet), not the OpenShift router
   - **Destination**: `demo-app-*` Pod
   - **Ports**: 8081 vs 8082 distinguishable
5. Correlate with pod events / restart count. If app `:8080` flows look healthy but `:8081`/`:8082` stop or show drops/high RTT → focus on **node networking / OVN / kubelet path**, not Ingress or Service Mesh edge.
6. Dashboard **NetObserv / Demo → Probes**:
   - Probe traffic by port and workload
   - Probe RTT p99 by port

**Talk track:** Probes are node-local HTTP GETs. They do not traverse the Route or Istio Gateway. Separating probe ports from app port avoids mixing “edge” and “kubelet” symptoms.

---

## Scenario B — Ingress edge → backend (Route path) (5 min)

**Story:** “Did the request enter via the OpenShift router and reach the demo app?”

### B1 — What you see for Route traffic (use this with `generate-traffic.sh`)

1. Clear filters that force `src_namespace=openshift-ingress` (**Ingress namespace**).
2. Enable **Demo app port**  
   (`Destination namespace` = `netobs-demo`, `Destination owner` = `demo-app`, `Destination port` = `8080`).
3. Or use **Node to demo app** (`Source kind` = `Node` + same destination filters).
4. Expected flows while curling the Route:
   - **Source kind**: **Node** (hostNetwork router / node IP) — namespace on the source is empty / N/A
   - **Destination**: `demo-app-*` **Pods** in `netobs-demo`, port **8080**
5. Optional check: compare `Source name` / host with `oc -n openshift-ingress get pods -o wide` node column.
6. Topology: aggregate by owner or node — node/router host → `demo-app`.

**Why “Ingress namespace” + `dst_namespace` looked broken:** those rows are usually router ↔ external (`dst_namespace` N/A). They are not the backend hop.

Do **not** expect destination kind **Service** for pure Route traffic.

**Talk track:**

| Observation | Likely layer |
|-------------|--------------|
| No Node → `demo-app:8080` while Route curls succeed | Enrichment/time range; widen window or check sampling |
| Node → Pod `:8080` present | Edge reached the app (OVN path OK for this hop) |
| App port OK, probes 8081/8082 bad | Probe/kubelet path, not Route |

Dashboard: **Ingress to Pod** — “Node → demo-app :8080”.

### B2 — When you *do* want Service VIP flows (ClusterIP)

```bash
./scripts/generate-traffic.sh --via-service
```

1. Quick filter **Services network** (`Destination kind` = Service).
2. Add namespace `netobs-demo` (or **Demo apps**).
3. Flows should show destination Service `demo-app` (and xlat to Pod in Scenario C).

---

## Scenario C — Ingress → Pod detail (+ PacketTranslation) (5 min)

**Story:** “Which concrete Pod handled the request — and how do Service VIP flows relate?”

### C1 — Route path (most common for this demo)

1. Use **Demo app port** / **Node to demo app** as in B1.
2. Confirm destination Pod names / IPs on port `8080`.
3. Topology at Pod aggregation: node → individual `demo-app-*` pods.

### C2 — Service VIP → Pod via xlat (needs ClusterIP traffic)

1. Run `./scripts/generate-traffic.sh --via-service` (keep Route generator if you want both).
2. Filter destination kind **Service**, namespace `netobs-demo`.
3. **Manage columns** → enable **Xlat** fields (Xlat Dst Kubernetes Object, Xlat Zone ID, …).
4. On a Service-bound row, show the translated **backend Pod** (`PacketTranslation`).
5. Switch aggregation to **Pod** and confirm the same backends on `:8080`.

**Talk track for customer attribution:**

```
# OpenShift Route (typical enrichment)
External client → HAProxy (hostNetwork)
                      ↓  seen in NetObserv as:
                 Node → Pod :8080   (dst_namespace=netobs-demo)
                 (no Service VIP hop; src_namespace often empty)

# ClusterIP / xlat
In-cluster client → Service ClusterIP → (xlat) concrete Pod :8080

# Mesh path (optional)
External → Route/LB → Istio gateway Pod → app Pod (+ sidecar)
```

- Traffic never leaves “external”: **outside / edge**
- No Node → `demo-app:8080` while Route curls succeed: check time range / filters (not `src_namespace=openshift-ingress`)
- Service VIP flows with no Pod xlat: **OVN / kube-proxy / backend selection**
- Reaches Pod but probes fail on 8081/8082 only: **OVN / node / kubelet probe path**
- Reaches Pod with drops/high RTT on 8080 too: **OVN / node / app saturation**

Dashboard: **Ingress to Pod** + **Latency** (RTT p50/p99); **Ingress to Service** only after `--via-service` or mesh VIP traffic.

---
## Scenario D — Route connection + bandwidth limits with siege (5 min)

**Story:** “What do rejected connections and capped throughput look like in NetObserv?”

Limits on the demo Route / pods (intentionally low):

| Layer | Limit |
|-------|--------|
| Route `concurrent-tcp` | 5 concurrent TCP conns per client IP |
| Route `rate-http` | 20 HTTP requests / 10s per client IP |
| Route `pod-concurrent-connections` | 5 maxconn per backend pod |
| Pod `kubernetes.io/egress-bandwidth` | 1M (also ingress 1M) |

```bash
# Exceed connection / request caps (expect failed transactions)
./scripts/siege-loadtest.sh --connections -c 25 -t 30S

# Pull /bulk (2 MiB) under the 1Mbit/s pod egress cap
./scripts/siege-loadtest.sh --bandwidth -c 4 -t 30S
```

1. While siege runs, Network Traffic → **Demo app port** / **Node to demo app**.
2. For **connections**: look for drops, short-lived flows, elevated failed rate in siege output; HAProxy rejects excess conns before (or at) the backend.
3. For **bandwidth**: siege “Throughput” stays low; NetObserv RTT / bytes panels show sustained but limited transfer to `demo-app` on `:8080`.
4. Dashboard: **Ingress to Pod**, **Latency**, and drop metrics if PacketDrop is enabled.

**Talk track:** Connection limits are enforced at the **Ingress/HAProxy** Route; bandwidth shaping is **OVN on the pod veth**. Separating those layers mirrors the customer question (edge vs OVN vs app).

---
## Scenario E — App egress to an external site (5 min)

**Story:** “Can we tell cluster-external calls apart from ingress / OVN / probes?”

The sample app exposes **`GET /external`**, which nginx proxies to:

`https://access.redhat.com/hydra/rest/securitydata/csaf.json?created_days_ago=10`

```bash
./scripts/generate-traffic.sh --external
# or: curl -sS -o /dev/null -w '%{http_code}\n' "http://$(oc -n netobs-demo get route demo-app -o jsonpath='{.spec.host}')/external"
```

1. Network Traffic → quick filter **Demo external egress**  
   (`Source namespace` = demo ns, destination external / empty subnet label).
2. Or quick filter **access-redhat-com** — matches `DstSubnetLabel=EXT:access-redhat-com`  
   (FlowCollector `customLabels` for the Akamai edge IPs behind `access.redhat.com`; see [`netobserv/subnet-labels-access-redhat.yaml`](../netobserv/subnet-labels-access-redhat.yaml). Label names cannot contain `.`.)
3. Expected pattern while `/external` is hit:
   - **Source**: `demo-app` Pod in `netobs-demo` (or mesh ns)
   - **Destination**: external (`dst_namespace` N/A), typically **TCP 443**, subnet label **EXT:access-redhat-com** when the peer IP is in the labeled set
   - Separate from Node→Pod Route backends and from probe ports 8081/8082
4. Optional: DNSTracking metrics / DNS flows for `access.redhat.com`.
5. Dashboard: **External** — “Egress to EXT:access-redhat-com”.

**Talk track:** This is the “external entity” leg of the customer question — egress originated **by the application**, not by the router or kubelet. Named subnet labels turn raw CDN IPs into a readable peer (`EXT:access-redhat-com`). Refresh the CIDR list when Akamai rotates addresses (`dig +short access.redhat.com A`).

---



## Scenario F — `oc netobserv packets` (pcap) for Ingress vs workload (5 min)

**Story:** “Promote a suspicious flow into a Wireshark-ready packet capture.”

Requires the CLI plugin: `oc netobserv version`. Full recipes: **[NETOBSERV-PACKETS.md](NETOBSERV-PACKETS.md)**.

1. Start traffic (`generate-traffic.sh` or siege) in one terminal.
2. Capture **workload** app port:

```bash
./scripts/netobserv-packets.sh workload
# equivalent:
# oc netobserv packets --protocol=TCP --port=8080 \
#   --regexes='SrcK8S_Namespace~^netobs-demo$|DstK8S_Namespace~^netobs-demo$' \
#   --max-time=2m --copy=true
```

3. Capture on the **Ingress router node** (hostNetwork path to the app):

```bash
./scripts/netobserv-packets.sh ingress-node
```

4. Optional: **probes** (`./scripts/netobserv-packets.sh probes`) and **external egress** (`./scripts/netobserv-packets.sh external` while `generate-traffic.sh --external` runs).
5. Open `./output/pcap/*.pcap` in Wireshark; correlate timestamps with Console **Network Traffic**.

**Talk track:** Console/FlowCollector = continuous enriched flows; `oc netobserv packets` = on-demand deep dive on the same Ingress or workload path without changing the FlowCollector.

---

## Scenario G — Wrong NetworkPolicy blocks the Service (5 min)

**Story:** “The pods are healthy, but every request to the application Service times out. Is this an application issue, or policy enforcement?”

This opt-in policy deliberately selects `demo-app`, leaves only the probe ports (`8081`, `8082`) open to all sources, and permits app port `8080` solely from a nonexistent namespace, `netobs-demo-clients`. It demonstrates a selector mistake without making the workload unready.

```bash
# Establish a successful baseline first
COUNT=3 ./scripts/generate-traffic.sh --via-route
COUNT=3 ./scripts/generate-traffic.sh --via-service

# Apply the intentionally wrong policy
./scripts/network-policy-scenario.sh enable app

# Route and ClusterIP requests now time out / fail, while probes stay healthy
COUNT=3 ./scripts/generate-traffic.sh --via-route
COUNT=3 ./scripts/generate-traffic.sh --via-service
oc -n netobs-demo get pods -l app=demo-app

# Always restore the normal demo state
./scripts/network-policy-scenario.sh disable app
```

1. In **Network Traffic**, first use **Demo app port** and inspect flows to `netobs-demo/demo-app:8080`. Compare the successful baseline with the failed interval.
2. Use **Probe ports** at the same time. The `:8081` / `:8082` flows and Ready pods demonstrate that this is not an application crash or kubelet-probe problem.
3. Inspect the selected policy: `oc -n netobs-demo describe networkpolicy demo-app-wrong-ingress`.
4. Watch **PacketDrop** / drop-related FlowCollector metrics if supported by the cluster CNI and agent version. A policy denial can also appear as a client timeout with no completed TCP flow; that absence, paired with the policy and healthy probes, is useful evidence.
5. Remove the policy and rerun the same requests. Recovery without redeploying the pods confirms the policy cause.

**Talk track:** A Kubernetes `NetworkPolicy` applies to Pods, not to a Service object. The Service VIP can still resolve and translate to a backend, but traffic is denied at the selected backend Pod. “The Service is up” and “the application is reachable” are therefore different claims.

NetworkPolicy ingress rules are additive. The current demo deployment has no competing allow policy; if your cluster adds one that permits `demo-app:8080`, inspect it first because it can keep the traffic reachable.

### Optional mesh path

After `./scripts/deploy.sh --with-mesh`, run the matching variant:

```bash
./scripts/network-policy-scenario.sh enable mesh
COUNT=3 ./scripts/generate-traffic.sh --via-route  # includes the mesh Route when present
./scripts/network-policy-scenario.sh disable mesh
```

The policy is evaluated on traffic to the workload Pod before the sidecar can deliver it to nginx. Depending on the Istio data-plane mode and CNI, flow records may show gateway/sidecar ports in addition to `8080`; use the workload destination and the policy selector as the stable attribution. Do not reuse this manifest as a mesh authorization policy: use Istio `AuthorizationPolicy` when the intended control is application-layer mesh access.

---

## Optional: Route vs Mesh comparison (3 min)

With `--with-mesh` deployed:

1. Generate traffic to both Route URLs (`generate-traffic.sh`).
2. Compare:
   - Route path: **Node →** `netobs-demo` **Pods** `:8080` (hostNetwork enrichment)
   - Mesh path: gateway / sidecar hops under `netobs-demo-mesh` (Pod→Pod more often visible)
3. Probe filters on **both** namespaces still show node→pod on 8081/8082 — probes are independent of mesh ingress.

**OSSM 3 note:** Mesh join uses `istio-injection=enabled` (or `istio.io/rev=...`). There is **no** `ServiceMeshMemberRoll` on OSSM 3.

---

## Close (1 min)

1. Show **NetObserv / Demo** dashboard as the ongoing watch surface.
2. Offer next steps: production LokiStack (replace `installDemoLoki`), raise eBPF `sampling`, add alerts on probe RTT / drop metrics.
3. Teardown: `scripts/undeploy.sh` (add `--flowcollector` to remove NetObserv runtime).
