# Garage

[Garage](https://garagehq.deuxfleurs.fr/) is the S3-compatible object store for the cluster. It holds the scraper logs in the `argo-logs` bucket and every service's logs in the `loki` bucket, both for 14 days. The `vault-backup` bucket has the last 90 [backups of Vaultwarden](../vaultwarden/README.md#backups), encrypted. It runs as one pod on the master, with its data on the SSD at `/mnt/ssd/garage`.

SeaweedFS was also tested on a Pi with the scraper's S3 client:

| | Garage v2.6.0 | SeaweedFS 4.59 |
|---|---|---|
| Memory | 6 MB | 63 to 132 MB |
| Image on disk | 94 MB | 1.08 GB |
| 300 uploads of 8 KB | 5.5 s | 4.4 s |

There is one copy of the data and no web console.

## Install

The SSD must be mounted and the `argo`, `monitoring`, and `vault` namespaces must exist, because the chart also writes the access keys there.

```bash
cd cluster
(cd ansible && ansible-playbook playbooks/deploy_s3_storage.yaml)
helm upgrade --install garage ./helm/garage -n storage --create-namespace
```

The `argo-logs` bucket is created on first start. [Loki](../loki/README.md#installation) and the Vaultwarden backup create their own. If `/mnt/ssd/garage` is missing the pod stays in `ContainerCreating` rather than writing to the SD card.

## Credentials

Access keys are generated on the first install and stored in the `garage-creds` secret in `storage`, `argo`, `monitoring`, and `vault`. They are never written to a file in this repo. Upgrades and uninstalls keep them.

```bash
export AWS_ACCESS_KEY_ID=$(kubectl get secret -n storage garage-creds -o jsonpath='{.data.accesskey}' | base64 -d)
export AWS_SECRET_ACCESS_KEY=$(kubectl get secret -n storage garage-creds -o jsonpath='{.data.secretkey}' | base64 -d)
export AWS_DEFAULT_REGION=us-east-1
export AWS_CA_BUNDLE=~/.homecloud/homecloud-ca.crt
```

## Reading logs

The easiest way is the **Services - Logs** dashboard in Grafana, filled by the [Loki chart](../loki/README.md). To get the files themselves, use an S3 client.

The last line points to the certificate file from the [networking chart](../networking/README.md#3-set-up-your-mac). Any S3 client works. With the AWS CLI and the variables above:

```bash
aws --endpoint-url https://garage.homecloud.internal s3 ls --recursive s3://argo-logs/
aws --endpoint-url https://garage.homecloud.internal s3 cp s3://argo-logs/swell-scraper-hourly/12-27-2026/04-27.log -
```

Keys are `<job>/<MM-DD-YYYY>/<HH-MM>.log`, in UTC.

| From | Endpoint |
|------|----------|
| Inside the cluster | `http://garage.storage.svc.cluster.local:3900` |
| Anywhere else | `https://garage.homecloud.internal` |

## Checking on it

```bash
kubectl get pods -n storage
kubectl logs -n storage deploy/garage
kubectl exec -n storage deploy/garage -- /garage status
kubectl exec -n storage deploy/garage -- /garage bucket info argo-logs
kubectl exec -n storage deploy/garage -- /garage bucket info loki   # Up to 10 GB, kept 14 days
```

## Values

| Value | Default | Purpose |
|-------|---------|---------|
| `image.tag` | `v2.6.0` | Garage version |
| `config.region` | `us-east-1` | Region clients must sign for |
| `config.bucket` | `argo-logs` | Bucket created on first start |
| `credentials.copyToNamespaces` | `[argo, monitoring, vault]` | Other namespaces that get the keys |
| `persistence.hostPath` | `/mnt/ssd/garage` | Data directory on the master |
| `ingress.host` | `garage.homecloud.internal` | Name outside the cluster |

## Uninstall

```bash
helm uninstall garage -n storage
```

The data in `/mnt/ssd/garage` and the key secrets are kept, so a reinstall picks up where it left off.
