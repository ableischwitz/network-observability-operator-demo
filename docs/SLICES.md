# Selective collection with FlowCollectorSlice

Use this when the customer wants **pre-defined triage scopes** and to turn collection on only for the namespaces involved in an incident — instead of storing all cluster flows all the time.

Requires Network Observability Operator with the **FlowCollectorSlice** API (approx. **1.11+**).

## Modes

| Mode | FlowCollector | What is collected |
|------|---------------|-------------------|
| **Global** (default demo) | [`netobserv/10-flowcollector.yaml`](../netobserv/10-flowcollector.yaml) | All namespaces (`slicesConfig.enable: false`) |
| **Slices / AllowList** | [`netobserv/slices/10-flowcollector-allowlist.yaml`](../netobserv/slices/10-flowcollector-allowlist.yaml) | Only namespaces that have an active `FlowCollectorSlice` (empty `namespacesAllowList`) |

There is a single `FlowCollector` named `cluster`. Switching mode **replaces** that CR.

```bash
./scripts/flowcollector-mode.sh global    # full cluster
./scripts/flowcollector-mode.sh slices    # allow-list only
./scripts/flowcollector-mode.sh status
```

## Situations (opt-in slices)

Pre-defined manifests live in [`netobserv/slices/situations/`](../netobserv/slices/situations/):

| Situation | Namespace | When to enable |
|-----------|-----------|----------------|
| `demo-app` | `netobs-demo` | Probe / Route / Node→Pod triage for the sample app |
| `demo-mesh` | `netobs-demo-mesh` | OSSM path comparison |
| `ingress-edge` | `openshift-ingress` | Router namespace peers (often external); backends still need an **app** slice |
| `customer-app.template` | (copy) | Customer workload template |

```bash
# After switching to slices mode:
./scripts/slice.sh list
./scripts/slice.sh enable demo-app
./scripts/generate-traffic.sh
# … run DEMO-SCRIPT scenarios …

./scripts/slice.sh disable demo-app
```

Enabling a situation = `oc apply` the slice. Disabling = `oc delete` the slice. No flows for that namespace are kept while the slice is absent (in AllowList mode).

## Customer talk track

1. **Day-0:** FlowCollector in AllowList mode, no situations active → low storage / noise.
2. **Incident:** apply the relevant situation slice(s) (app ns ± ingress ns) with `sampling: 1`.
3. **Investigate** with the same NetObserv UI filters / FlowMetrics as the global demo.
4. **Close:** delete the situation slice(s); collection for those namespaces stops.

Optional: keep a permanent `namespacesAllowList` entry for `/netobserv.*/` or platform namespaces if you always want a baseline.

## Notes

- `FlowCollectorSlice` is **namespace-scoped**. Presence of the CR in a namespace opts that namespace into collection under AllowList.
- Slice `spec.sampling` can tighten sampling for that tenant while the situation is active.
- Slice `spec.subnetLabels` can add EXT: labels for that investigation (labels apply cluster-wide once defined).
- Route backends remain **Node → Pod** into the **app** namespace; enabling only `ingress-edge` is not enough to see `demo-app:8080` backends — enable **`demo-app`** (or the customer app slice) for that.
