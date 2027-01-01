# Renewing the Kubernetes Certificates

For the alert **The Kubernetes login of your Mac is about to expire**, or when `kubectl` says `certificate has expired`. It takes about 5 minutes.

The certificates last a year. k3s renews its own when it restarts within about 3 months of the end, and the [monthly patching](../helm/patching/monthly-patching.md) restarts every Pi, so those take care of themselves. **The copy on your Mac is never renewed**, only replaced.

## 1. Look at the Dates

On your Mac:

```bash
grep client-certificate-data ~/.kube/k3sconfig | awk '{print $2}' | base64 -d | openssl x509 -noout -enddate
```

On the Pis. Lines with `CertSign` are the authorities, which last 10 years:

```bash
for pi in master worker1 worker2 worker3; do
  echo "== $pi"
  ssh $pi 'sudo k3s certificate check --output table 2>&1 | grep -v CertSign'
done
```

## 2. Renew Them on the Pis

Only if one has less than 3 months left, which means that the patching has not run for a while. Restart one Pi at a time. Running services keep running, but the first command stops `kubectl` for about a minute:

```bash
ssh master 'sudo systemctl restart k3s'
kubectl get nodes                                  # Wait until this answers
ssh worker1 'sudo systemctl restart k3s-agent'     # Then worker2 and worker3
```

Look at the dates again. They should be a year away. If they are not, more than 3 months were left, and there is nothing to do yet.

## 3. Copy the Login to Your Mac

```bash
ssh master 'sudo cat /etc/rancher/k3s/k3s.yaml' |
  sed 's|https://127.0.0.1:6443|https://master.homecloud.internal:6443|' > /tmp/k3sconfig
KUBECONFIG=/tmp/k3sconfig kubectl get nodes
```

If that lists the nodes, use it. `~/.kube/config` is a copy of the same login:

```bash
install -m 600 /tmp/k3sconfig ~/.kube/k3sconfig
install -m 600 /tmp/k3sconfig ~/.kube/config
rm /tmp/k3sconfig
```

If you keep other clusters in `~/.kube/config`, skip its line and copy only the new login into it.

`ansible-playbook playbooks/deploy_kubernetes.yaml`, in `cluster/ansible`, does the same for `~/.kube/k3sconfig`, and keeps the server address that is in it.

## 4. Set the Next Date

Set `expires` of `kubernetes-certificate` in the [cluster-secrets values](../helm/cluster-secrets/values.yaml) to the new date from step 1, and push it to `main`.

## If It Does Not Work

- **`kubectl` has already stopped**: everything here uses SSH, so it still works
- **`ssh master` does not answer**: at home, use `ssh -i ~/.ssh/cluster_key pi@master.local`
- **k3s does not start again**: `ssh master 'sudo journalctl -u k3s -n 50'`
