# Glance Helm Chart

[Glance](https://github.com/glanceapp/glance) is the home page of the cluster: **https://glance.homecloud.internal**. It has no login, loads nothing from the internet, and shows only this cluster.

| Box | Shows | From |
|---|---|---|
| Top row | Services up, uptime, nodes, pods, restarts, log errors, web requests | Prometheus, Loki |
| Needs Attention | Only what is wrong right now | Prometheus |
| Services | Each service, its uptime, and its response time | Uptime Kuma |
| Capacity | The whole cluster's processor and memory, the SSD, the fullest and hottest Pi, and the VM | Prometheus |
| Tailscale | Devices, whether they are online, and their traffic today | Tailscale |
| Pi-hole | Lookups and how many were blocked | Pi-hole |
| Log Errors, Web Requests | Which services have the most today | Loki |
| Scheduled Jobs, Storage, Security | Scrapers, space used, certificate, secrets, and SSH blocks | Prometheus, Loki |

Details are one click away in [Grafana](../grafana/README.md). The colors are [Kanagawa](https://github.com/rebelot/kanagawa.nvim) dark.

## Installation

Needs Prometheus, Loki, Uptime Kuma, and Pi-hole. The Pi-hole password comes from the `pihole-login` item in Vaultwarden, through [cluster-secrets](../cluster-secrets/README.md), and the pod waits until it arrives. Run these from `cluster/`:

```bash
helm upgrade cluster-secrets ./helm/cluster-secrets -n vault
helm upgrade --install glance ./helm/glance -n monitoring
```

## Changing the Page

| To change | Edit |
|---|---|
| The services listed | `home` in the [`HomeService`](../homecloud-operator/README.md#homeservice) of each. For something with no page and no check, `background` in [`values.yaml`](./values.yaml) |
| The boxes | [`files/glance.yml`](./files/glance.yml) |
| The look | [`files/homecloud.css`](./files/homecloud.css) |

Then push to `main`. A new service also needs an icon in `files/icons/`, named after its `icon`. Handrail uses its own Fold logo. Keep `files/icons/handrail.svg` in sync with `../../handrail/app/assets/images/icon.svg`. The other service icons are from [Dashboard Icons](https://github.com/homarr-labs/dashboard-icons) (Apache 2.0).

Glance fills in names like `${DOMAIN}` everywhere in `glance.yml`, even in comments. One it does not know stops it from starting.

## The Trust Page

Glance also serves **http://trust.homecloud.internal**, where a new device gets the certificate that it has to trust. It shows the steps for that device, and phones start the download by themselves. The file comes from the cluster, so it is always the current one. Uptime Kuma downloads the certificate every minute, and sends an alert to your phone if that fails. The page also has a tile on the home page. The page is [`files/trust.html`](./files/trust.html).

## Troubleshooting

```bash
kubectl logs -n monitoring deploy/glance
```

- **A red `ERROR` box**: that source is not answering. The other boxes keep working
- **Pi-hole shows `401`**: the password just changed. Glance is restarted for you within about 20 minutes
- **A gray dot**: nothing in Uptime Kuma or Kubernetes has that name. Set `home.workload` to its Deployment or DaemonSet
