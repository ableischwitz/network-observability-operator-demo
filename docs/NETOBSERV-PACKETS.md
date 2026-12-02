# On-demand packet capture with `oc netobserv packets`

Use the Network Observability **CLI plugin** for short, focused **pcap** captures when Console flows are not enough (payload inspection, TCP handshake detail, correlating Ingress vs workload).

This is **separate** from the Operator / FlowCollector: you need the `oc netobserv` plugin installed (`oc netobserv version`). Captures should stay short (a few minutes). Output lands under `./output/pcap/*.pcap` (open in Wireshark).

While capturing, generate traffic in another terminal (`generate-traffic.sh`, `siege-loadtest.sh`, or curl).

---

## Prerequisites

```bash
oc netobserv version
# Optional helpers
command -v wireshark || command -v tshark
```

Cluster-admin (or equivalent) is typically required to deploy the ephemeral eBPF agents / collector.

Stop a stuck capture with `Ctrl+C`, then if needed:

```bash
oc netobserv stop
oc netobserv cleanup
```

---

## Demo recipes (netobs-demo)

### 1) Workload — application port `:8080`

Capture TCP to/from the demo app namespace on the app port (Route backends + in-cluster clients).

```bash
# Terminal A — traffic
./scripts/generate-traffic.sh --via-route

# Terminal B — packets (exact port either side)
oc netobserv packets \
  --protocol=TCP \
  --port=8080 \
  --regexes='SrcK8S_Namespace~^netobs-demo$|DstK8S_Namespace~^netobs-demo$' \
  --max-time=2m \
  --max-bytes=20000000 \
  --copy=true
```

Narrow to a single pod IP (from `oc -n netobs-demo get pod -o wide`):

```bash
POD_IP=$(oc -n netobs-demo get pod -l app=demo-app -o jsonpath='{.items[0].status.podIP}')
oc netobserv packets --protocol=TCP --peer_ip="${POD_IP}" --port=8080 --max-time=2m --copy=true
```

**What to look for in the pcap:** HTTP requests on 8080, SYN/ACK completeness, retransmits when siege trips Route/pod limits.

---

### 2) Workload — probe ports `:8081` / `:8082`

```bash
./scripts/generate-traffic.sh --via-route   # optional; probes run continuously from kubelet

oc netobserv packets \
  --protocol=TCP \
  --ports=8081,8082 \
  --regexes='DstK8S_Namespace~^netobs-demo$' \
  --max-time=2m \
  --copy=true
```

**What to look for:** short HTTP GETs from the **node** to the pod IPs on 8081/8082 (not from `openshift-ingress`).

---

### 3) Ingress node — traffic on the router’s node toward the app

OpenShift Ingress is usually **hostNetwork**. Capture on the node that runs a router pod, filtered to the demo app port:

```bash
ROUTER_NODE=$(oc -n openshift-ingress get pod \
  -l ingresscontroller.operator.openshift.io/deployment-ingresscontroller=default \
  -o jsonpath='{.items[0].spec.nodeName}')

echo "Capturing on router node: ${ROUTER_NODE}"

# Terminal A
./scripts/generate-traffic.sh --via-route

# Terminal B
oc netobserv packets \
  --node-selector="kubernetes.io/hostname:${ROUTER_NODE}" \
  --protocol=TCP \
  --port=8080 \
  --max-time=2m \
  --copy=true
```

Optional: also include HTTP/S on the router’s front ends:

```bash
oc netobserv packets \
  --node-selector="kubernetes.io/hostname:${ROUTER_NODE}" \
  --protocol=TCP \
  --ports=80,443,8080 \
  --max-time=2m \
  --copy=true
```

**What to look for:** packets leaving the node toward pod overlay IPs on 8080 while you curl the Route; compare with a workload-scoped capture from recipe 1.

---

### 4) Ingress namespace regex (when enrichment shows `openshift-ingress`)

Useful for non-hostNetwork peers or when live filters show Ingress-related names:

```bash
oc netobserv packets \
  --protocol=TCP \
  --regexes='SrcK8S_Namespace~^openshift-ingress$|DstK8S_Namespace~^openshift-ingress$' \
  --max-time=2m \
  --copy=true
```

Remember: Route **backends** to `demo-app` often enrich as **Node → Pod**, so recipe 3 (node selector) is usually clearer for that hop.

---

### 5) Workload egress — `/external` → `access.redhat.com:443`

```bash
# Terminal A
./scripts/generate-traffic.sh --external

# Terminal B
oc netobserv packets \
  --protocol=TCP \
  --dport=443 \
  --regexes='SrcK8S_Namespace~^netobs-demo$' \
  --max-time=2m \
  --copy=true
```

Or pin the pod IP:

```bash
POD_IP=$(oc -n netobs-demo get pod -l app=demo-app -o jsonpath='{.items[0].status.podIP}')
oc netobserv packets --protocol=TCP --peer_ip="${POD_IP}" --dport=443 --max-time=2m --copy=true
```

**What to look for:** TLS ClientHello toward external IPs; DNS may appear as separate UDP/53 flows (`oc netobserv flows` is better for DNS metadata).

---

### 6) Mesh workload (if `--with-mesh` was deployed)

```bash
oc netobserv packets \
  --protocol=TCP \
  --port=8080 \
  --regexes='SrcK8S_Namespace~^netobs-demo-mesh$|DstK8S_Namespace~^netobs-demo-mesh$' \
  --max-time=2m \
  --copy=true
```

---

## Live table tips

While the capture runs:

1. Use the **live table filter** prompt to refine (e.g. pod name / namespace).
2. **PageUp / PageDown** cycle enrichment columns (Resource, Zone, Host, Owner, …).
3. **Ctrl+C** ends the capture and (with `--copy=true`) pulls pcaps locally.

---

## Helper script

Print or run the recipes above:

```bash
./scripts/netobserv-packets.sh list
./scripts/netobserv-packets.sh workload      # app :8080
./scripts/netobserv-packets.sh probes        # :8081,:8082
./scripts/netobserv-packets.sh ingress-node  # router node + :8080
./scripts/netobserv-packets.sh external      # demo egress :443
```

---

## Flows vs packets

| Goal | Command |
|------|---------|
| Enriched metadata, DNS, drops, RTT, xlat | `oc netobserv flows …` or Console **Network Traffic** |
| Byte-level pcap / Wireshark | `oc netobserv packets …` |

Example flows companion for the same demo namespace:

```bash
oc netobserv flows \
  --regexes='SrcK8S_Namespace~^netobs-demo$|DstK8S_Namespace~^netobs-demo$' \
  --protocol=TCP \
  --port=8080 \
  --max-time=2m \
  --copy=true
```
