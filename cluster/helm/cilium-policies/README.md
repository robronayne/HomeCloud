# Cilium Policies Helm Chart

The rules for which pods can reach the sensitive services, and what the scrapers can reach. What they do, and how to go from reporting to blocking, is in the [Cilium README](../cilium/README.md#the-rules).

It is a chart of its own because Cilium has to be running before Kubernetes accepts the rules.

## Adding a Service

Add it to `policies` in [`values.yaml`](./values.yaml). A pod that no rule covers accepts connections from everywhere. Leave Traefik out: the [`HomeService`](../homecloud-operator/README.md#homeservice) of a page allows it.

| Value | Purpose |
|---|---|
| `podNetwork` | The addresses of pods in k3s |
| `policies[].labels` | The pod that the rule is about |
| `policies[].from` | Namespace, labels, and ports of what can connect. Without it, everything can |
| `policies[].to` | The same for what it can connect to. Also `cidr`, with exceptions, and `entity`. Without it, everything |
