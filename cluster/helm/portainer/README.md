# Portainer Helm Chart

[Portainer](https://www.portainer.io/) is a web page for looking at and managing everything in Kubernetes, and the containers on the [WSL VM](../../../vm/README.md): **https://portainer.homecloud.internal**.

**It has full control of the cluster and the VM's containers**, so keep its password in Vaultwarden. Like the other services, it is only reachable over Tailscale.

[Flux](../../flux/README.md) deploys the charts in this repository. Use Portainer to look around, read logs, and restart things. Make lasting changes in Git, or Flux can undo them.

## Installation

Flux installs it. To do it by hand, run this from `cluster/`, after [networking](../networking/README.md) and [gluetun](../gluetun/README.md):

```bash
helm upgrade --install portainer ./helm/portainer -n portainer --create-namespace
kubectl rollout status -n portainer deploy/portainer
```

## Logging In

The username is `admin`. The password is generated on the first install. Copy it into a Vaultwarden item:

```bash
kubectl get secret -n portainer portainer-admin -o jsonpath='{.data.password}' | base64 -d | pbcopy
```

The secret is only used to create the account. If you change the password on the web page, the secret keeps the old one.

On a new install, choose **Get Started** to connect Portainer to the cluster it runs on.

## The WSL VM

Portainer reaches the VM through an agent there. The chart generates the password they share. To connect them, once:

1. Install the agent, from a computer where `kubectl` works: `cd vm/ansible && ansible-playbook playbooks/site.yaml --tags monitoring`
2. In Portainer, choose **Environments → Add environment → Docker Standalone → Agent**
3. Enter the name `vm` and the address `vm.networking.svc.cluster.local:9001`, and choose **Connect**

Change the containers' settings in this repository, not here, or the next deploy undoes them.

## Configuration

| Parameter | Description | Default |
|---|---|---|
| `ingress.host` | Name Portainer is reached by | `portainer.homecloud.internal` |
| `config.adminSecretName` | Secret with the generated password | `portainer-admin` |
| `config.agentSecretName` | Secret with the password for the VM's agent | `portainer-agent` |
| `proxy.enabled` | Reach the internet through ProtonVPN, its only way out | `true` |
| `persistence.size` | Storage size | `512Mi` |

## Uninstalling

Remove it from [`releases.yaml`](../../flux/releases/releases.yaml) and push, then:

```bash
kubectl delete helmrelease -n portainer portainer
```

This deletes its accounts and settings, but keeps the first password.

## Troubleshooting

```bash
kubectl logs -n portainer deploy/portainer
```
