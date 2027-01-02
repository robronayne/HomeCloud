# Cilium Helm Chart

[Cilium](https://cilium.io/) shows which services talk to each other, and can limit who reaches the sensitive ones.

This chart is the official one with our settings. The rules are in the [cilium-policies](../cilium-policies/values.yaml) chart.

```
pod ──► Flannel (k3s) ──► Cilium ──► pod
                             └──► Hubble ──► Prometheus ──► Grafana, Network - Security
```

It runs on top of the network that comes with k3s and does not replace it. Pods keep their addresses. If Cilium stops, pods keep running, talking, and starting without it.

## The Rules

| Service | Who can connect |
|---|---|
| Vaultwarden | Traefik, Cluster Secrets |
| Garage | Traefik, Loki, Prometheus, the scrapers, and the Vaultwarden backup |
| Portainer | Traefik |
| Loki | Traefik, Fluent Bit, Grafana, Prometheus, Handrail, Glance, and Uptime Kuma |
| Prometheus | Traefik, the `monitoring` namespace, and the patching |
| Alertmanager | Prometheus, Loki, Handrail, and HomeCloud Operator |
| Handrail | Traefik, Prometheus, and Alertmanager |

Two more rules are about what a pod can reach, because it handles content from the internet:

| Service | What it can connect to |
|---|---|
| The scrapers | DNS, Garage, Gluetun, PostgreSQL, and the Kubernetes API, where Argo reports the result. Not Traefik, so none of the web pages |
| Gluetun | The internet. Its proxy would otherwise pass the scrapers on to pods on its own Pi |

**They only report for now.** The Network - Security dashboard in Grafana lists every connection that no rule allows, but nothing is blocked.

Traefik is allowed by the [`HomeService`](../homecloud-operator/README.md#homeservice) of each page, and the rest is in [`cilium-policies`](../cilium-policies/values.yaml).

The [VPN lockdown](../homecloud-operator/README.md#vpnegress) is separate. k3s enforces it, with or without Cilium.

## Enforcing the Rules

1. **Restart what was running before Cilium.** Cilium only knows pods that started after it, and would block Traefik as a stranger. This takes each service down for up to a minute:

   ```bash
   kubectl rollout restart -n kube-system deploy/traefik deploy/coredns
   for n in vault storage portainer monitoring vpn; do kubectl rollout restart -n $n deploy; done
   kubectl get ciliumendpoints -A   # Every pod in these namespaces should be listed
   ```

2. **Wait a week**, so that the nightly and weekly jobs have run too
3. **Look at Connections No Rule Allows** in the Network - Security dashboard. Add what is missing to [`cilium-policies/values.yaml`](../cilium-policies/values.yaml)
4. **When it stays empty**, set `policyAuditMode: false` in [`values.yaml`](./values.yaml)

## Watching Traffic

Cilium on each Pi sees the traffic of that Pi. To follow a pod, first find its node with `kubectl get pod -o wide`:

```bash
P=$(kubectl get pod -n kube-system -l k8s-app=cilium --field-selector spec.nodeName=worker3 -o name)
kubectl exec -n kube-system $P -c cilium-agent -- hubble observe --namespace vault --follow
kubectl exec -n kube-system $P -c cilium-agent -- hubble observe --verdict AUDIT   # No rule allows these
```

## Two Settings That Must Stay

k3s enforces the VPN lockdown by marking packets, and Cilium uses the same marks by default. In tests, about half of all pods could then reach the internet without the VPN. `enableIdentityMark: false` prevents that.

`k8sNetworkPolicy.enabled: false` leaves Kubernetes NetworkPolicies to k3s. Cilium reads the address ranges in them differently, and would stop pods from reaching each other.

After every update of Cilium, homecloud-operator [tests the lockdown](../homecloud-operator/README.md#vpnegress) with 6 pods in each namespace, and sends an alert if one gets out. To see the results, a few minutes later:

```bash
kubectl get vpnegress -A
```

## Installation

Flux installs both charts. On a cluster without Flux, run these from `cluster/`:

```bash
helm dependency build ./helm/cilium
helm upgrade --install cilium ./helm/cilium -n kube-system --wait
helm upgrade --install cilium-policies ./helm/cilium-policies -n kube-system
```

## Updating

Change the version under `dependencies` in [`Chart.yaml`](./Chart.yaml), run `helm dependency update ./helm/cilium`, and commit `Chart.lock` too. Go up one minor version at a time.

## Removing It

Pause both in Flux, then uninstall them. Pods keep working:

```bash
helm uninstall cilium-policies cilium -n kube-system
```

## Troubleshooting

```bash
kubectl get pods -n kube-system -l k8s-app=cilium -o wide
kubectl exec -n kube-system ds/cilium -c cilium-agent -- cilium-dbg status
kubectl logs -n kube-system ds/cilium -c cilium-agent
```

- **New pods stay in `ContainerCreating` on one Pi** with `cilium-cni` in their events: Cilium crashed there without cleaning up. Delete `/var/lib/rancher/k3s/agent/etc/cni/net.d/05-cilium.conflist` on that Pi, and pods start without Cilium
