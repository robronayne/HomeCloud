# Handrail Helm Chart

[Handrail](../../handrail/README.md) explains each alert on your phone, and has buttons for the repair. Its page is **https://handrail.homecloud.internal**. What it can do, and how to set it up, is in [its own README](../../handrail/README.md).

## Installation

Needs [homecloud-operator](../homecloud-operator/README.md#installation) and [cluster-secrets](../cluster-secrets/README.md). Run this from `cluster/`:

```bash
helm upgrade --install handrail ./helm/handrail -n monitoring
kubectl rollout status -n monitoring deploy/handrail
```

The pod says `CreateContainerConfigError` until `handrail-login` and `handrail-database` have come from Vaultwarden. Then go on with [step 2](../../handrail/README.md#setting-it-up).

## Values

| Value | Purpose |
|---|---|
| `config.restart` | Which deployments have a restart button, by namespace. Also the permission for it |
| `config.stop` | Which namespaces can be stopped. Also the permission for it |
| `config.machines`, `config.vm` | The Pis and the VM, their backups, and which containers can be restarted. Keep `vm` in step with `vm/ansible/group_vars/all.yaml` |
| `config.family` | A page in plain words for the others at home, at `/family`. **It has no login**, so it is off |
| `secrets` | The names of the secrets, and who creates each |
| `priority` | It makes others wait when the Pis have too little room |

## What It Creates

- The app, its [`HomeService`](../homecloud-operator/README.md#homeservice) for the name, the uptime check and the home page, and a priority class
- An account with [few permissions](./templates/rbac.yaml), and [rules](./templates/admission.yaml) that limit them further
- `handrail-internal`, with the key of its cookies and the token that Alertmanager uses. It is generated once and kept

`tests/permissions.sh` tries every button and what must never work on a Kubernetes in Docker. It connects to no other cluster.

## Troubleshooting

```bash
kubectl describe pod -n monitoring -l app.kubernetes.io/name=handrail
kubectl logs -n monitoring deploy/handrail
```

- **`Handrail may only restart a deployment`**, or another message like it: a rule in `admission.yaml` refused a button
- **`Permission denied (publickey)`**: that Pi or the VM does not know the key. Run the [playbook](../../handrail/README.md#setting-it-up) again
- **`Host key verification failed`**: the Pi or the VM was set up again. The same playbook fixes it
- **The database does not answer**: see whether the `postgres` Pi is up, and run `deploy_handrail.yaml` again
