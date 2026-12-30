# Kyverno Helm Chart

[Kyverno](https://kyverno.io/) checks everything that is deployed to the cluster. If it breaks a rule, Kyverno refuses it and says why.

This chart is the official one with our settings. The rules are in the [kyverno-policies](../kyverno-policies/values.yaml) chart.

## The Rules

These refuse a deployment. Everything in the cluster already followed them when they were added.

| Rule | Why | Except |
|---|---|---|
| `disallow-privileged` | A privileged container has full control of its Pi | `falco` |
| `disallow-host-namespaces` | Goes around network rules, and shows the processes of the Pi | |
| `restrict-host-paths` | Only folders on a list, such as `/mnt/ssd/`. Others can hold the keys to the cluster | `falco` |
| `restrict-capabilities` | Some capabilities are enough to take over a Pi | `falco`, `vpn` |
| `restrict-registries` | Only Docker Hub, `ghcr.io`, `quay.io` and `registry.k8s.io` | |
| `require-image-version` | `latest` can change at any restart | |
| `disallow-default-namespace` | The default namespace has no network rules | |
| `restrict-open-ports` | A LoadBalancer or NodePort opens a port on every Pi, without a login | `apps`, `dns` |

These only report it, because some services do not follow them yet:

| Rule | Why |
|---|---|
| `require-memory-limit` | A leak could freeze a Pi |
| `require-non-root` | Root in a container is one bug away from root on the Pi | `homecloud`, to measure volumes |
| `disallow-privilege-escalation` | Stops a process from gaining rights |
| `require-dropped-capabilities` | Services rarely need any |

No rule applies to `kube-system`, `flux-system` and `kyverno`. A bad rule can never stop you from repairing the cluster.

## When Something Is Refused

You do not get an alert. The Network - Security dashboard in Grafana lists it, and the reason is in the status of the release:

```bash
flux get helmreleases -A
```

Fix the chart. If the service really needs it, add its namespace to `exceptNamespaces` of that rule, or its folder or registry to `allowed`, in [`kyverno-policies/values.yaml`](../kyverno-policies/values.yaml).

To try a change without deploying it:

```bash
helm template my-app ./helm/my-app -n apps | kubectl apply --dry-run=server -n apps -f -
```

## What Breaks a Rule Now

The **Network - Security** dashboard in Grafana, or:

```bash
kubectl get policyreports -A
kubectl describe policyreport -n monitoring <name>
```

Kyverno checks what is already running every 6 hours. It never stops anything that is running.

To make a rule stricter, wait until the dashboard no longer lists it, then change its `action` from `Audit` to `Deny`.

## Installation

Flux installs both charts. On a cluster without Flux, run these from `cluster/`:

```bash
helm dependency build ./helm/kyverno
helm upgrade --install kyverno ./helm/kyverno -n kyverno --create-namespace --wait
helm upgrade --install kyverno-policies ./helm/kyverno-policies -n kyverno
```

## Updating

Change the version under `dependencies` in [`Chart.yaml`](./Chart.yaml), raise the chart's own `version`, and run `helm dependency update ./helm/kyverno`. Commit `Chart.lock` too.

**Flux only deploys this chart when its own `version` changes.** Each upgrade runs jobs and writes almost 1 MB to the Kubernetes database, so other commits skip it. The rules are not affected.

## Troubleshooting

- **Kyverno is down**: everything can still be deployed, unchecked. You get an alert after 20 minutes
- **Remove it in a hurry**: `kubectl delete validatingwebhookconfigurations -l webhook.kyverno.io/managed-by=kyverno` stops all checks. Kyverno creates them again, so pause it in Flux and run `helm uninstall kyverno -n kyverno` to remove it

```bash
kubectl get pods -n kyverno
kubectl get validatingpolicies.policies.kyverno.io
kubectl logs -n kyverno deploy/kyverno-admission-controller
```
