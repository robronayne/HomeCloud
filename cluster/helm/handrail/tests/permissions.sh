#!/bin/bash
# Tries what the buttons do, and what they must never be able to do, on a real Kubernetes API with
# the permissions of this chart. It starts one in Docker for that, and connects to no other cluster.
# Needs docker and helm. Takes about a minute.
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE=${K3S_IMAGE:-rancher/k3s:v1.37.4-k3s1}
NAME=handrail-permissions-$$
FAILED=0

# Without a login for any other cluster, whatever happens
kube() { docker exec -i "$NAME" kubectl "$@"; }
app() { kube --as=system:serviceaccount:monitoring:handrail "$@"; }

works() {
  local what=$1 output; shift
  if output=$("$@" 2>&1); then echo "ok      $what"; else echo "FAILED  $what: $output"; FAILED=1; fi
}
# The second word is what the refusal has to say, so that a typing mistake is no success
refused() {
  local what=$1 why=$2 output; shift 2
  if output=$("$@" 2>&1); then
    echo "FAILED  $what was allowed"; FAILED=1
  elif [[ $output == *"$why"* ]]; then
    echo "ok      no: $what"
  else
    echo "FAILED  $what failed for another reason: $output"; FAILED=1
  fi
}
# shellcheck disable=SC2317,SC2329 # works and refused call it
create() { app create -f - <<< "$1"; }

trap 'docker rm -f "$NAME" > /dev/null 2>&1' EXIT
docker run -d --name "$NAME" --privileged "$IMAGE" server --disable-agent \
  --disable traefik,metrics-server,local-storage,coredns,servicelb --disable-network-policy --disable-cloud-controller > /dev/null
for _ in $(seq 60); do kube get namespace default > /dev/null 2>&1 && break; sleep 1; done

for file in ../homecloud-operator/crds/*.yaml "${CRDS:-tests/crds.yaml}"; do kube create -f - < "$file" > /dev/null; done
kube wait --for=condition=Established crd --all --timeout=30s > /dev/null
for namespace in apps argo dns external-secrets flux-system monitoring networking portainer storage vault vpn; do kube create namespace "$namespace" > /dev/null; done
kube apply -f - < tests/fixtures.yaml > /dev/null
helm template handrail . -n monitoring | kube apply -f - > /dev/null
kube patch vpnegress vpn -n apps --subresource=status --type=merge \
  -p '{"status":{"testedAt":"2027-01-01T00:00:00Z","result":"Leak","leaks":"3/6"}}' > /dev/null
# A moment until the rules count
for _ in $(seq 30); do
  [[ $(app annotate externalsecret protonvpn -n vpn evil=1 --overwrite 2>&1) == *"only ask for a new copy"* ]] && break
  sleep 1
done

# ------------------------------------------------------------------------------
# What the buttons do
# ------------------------------------------------------------------------------
works "restart a service" app rollout restart deployment/vaultwarden -n vault
sleep 2 # kubectl restarts something once a second at most
works "restart it again" app rollout restart deployment/vaultwarden -n vault
works "stop a service" app scale deployment syncthing -n apps --replicas=0
works "start a service" app scale deployment syncthing -n apps --replicas=1
works "load a secret" app annotate externalsecret protonvpn -n vpn force-sync=1 --overwrite
works "ask Flux to look" app annotate gitrepository flux-system -n flux-system reconcile.fluxcd.io/requestedAt=1 --overwrite
works "test the VPN lockdown" app patch vpnegress vpn -n apps --subresource=status --type=merge -p '{"status":{"testedAt":null}}'
works "take a Pi out of service" app cordon worker1
works "put it back" app uncordon worker1
window() { echo "{apiVersion: homecloud.internal/v1alpha1, kind: MaintenanceWindow, metadata: {name: $1}, spec: {machines: $2, duration: $3, reason: x}}"; }
works "quiet a Pi" create "$(window handrail-worker1 '[worker1]' 1h)"
works "end the quiet" app delete maintenancewindow handrail-worker1 --ignore-not-found
works "end it when there is none" app delete maintenancewindow handrail-worker1 --ignore-not-found
works "back up the passwords" app create job -n vault --from=cronjob/vaultwarden-backup vaultwarden-backup-handrail-1
workflow() { echo "{apiVersion: argoproj.io/v1alpha1, kind: Workflow, metadata: {generateName: $1, namespace: argo}, spec: {entrypoint: all, templates: [{name: all, container: {image: \"$2\"}}]}}"; }
works "start the patching" create "$(workflow patching- example/x:1)"

# ------------------------------------------------------------------------------
# What nobody can do with its account
# ------------------------------------------------------------------------------
refused "read a secret" forbidden app get secret secret -n vault
refused "list the secrets of its own namespace" forbidden app get secrets -n monitoring
refused "read a configmap" forbidden app get configmap config -n monitoring
refused "read the log of a pod" forbidden app get --raw /api/v1/namespaces/vault/pods/x/log
refused "run something in a pod" forbidden app create --raw '/api/v1/namespaces/vault/pods/x/exec?command=sh' -f - <<< '{}'
refused "create a pod" forbidden app run evil -n monitoring --image=example/evil:1
refused "delete a deployment" forbidden app delete deployment vaultwarden -n vault
refused "restart what is not in the list" forbidden app rollout restart deployment/other -n vault
refused "stop Vaultwarden" "forbidden" app scale deployment vaultwarden -n vault --replicas=0
refused "stop it the other way" "only restart" app patch deployment vaultwarden -n vault -p '{"spec":{"replicas":0}}'
refused "run another image" "only restart" app set image deployment/vaultwarden -n vault x=example/evil:1
refused "mount something" "only restart" app patch deployment vaultwarden -n vault -p '{"spec":{"template":{"spec":{"volumes":[{"name":"v","secret":{"secretName":"secret"}}]}}}}'
refused "change another annotation of the pods" "only restart" app patch deployment vaultwarden -n vault -p '{"spec":{"template":{"metadata":{"annotations":{"checksum/config":"x"}}}}}'
refused "remove one" "only restart" app patch deployment vaultwarden -n vault -p '{"spec":{"template":{"metadata":{"annotations":{"checksum/config":null}}}}}'
refused "relabel a deployment" "only restart" app label deployment vaultwarden -n vault evil=1
OWNER='{"metadata":{"ownerReferences":[{"apiVersion":"v1","kind":"ConfigMap","name":"none","uid":"00000000-0000-0000-0000-000000000000"}]}}'
refused "have a deployment cleaned up" "only restart" app patch deployment vaultwarden -n vault -p "$OWNER"
refused "have a secret cleaned up" "only ask for a new copy" app patch externalsecret protonvpn -n vpn --type=merge -p "$OWNER"
refused "start ten of something" "only stop" app scale deployment syncthing -n apps --replicas=10
refused "point a secret elsewhere" "only ask for a new copy" app patch externalsecret protonvpn -n vpn --type=merge -p '{"spec":{"refreshInterval":"1s"}}'
refused "point Flux elsewhere" "only ask Flux" app patch gitrepository flux-system -n flux-system --type=merge -p '{"spec":{"url":"https://evil.example"}}'
refused "call a leak safe" "not change its answer" app patch vpnegress vpn -n apps --subresource=status --type=merge -p '{"status":{"testedAt":null,"result":"Safe"}}'
refused "change the VPN lockdown" forbidden app patch vpnegress vpn -n apps --type=merge -p '{"spec":{"test":{"pods":1}}}'
refused "relabel a Pi" "gets new services" app label node worker1 evil=1
refused "taint a Pi" "gets new services" app taint node worker1 evil=1:NoExecute
refused "delete a Pi" forbidden app delete node worker1
refused "quiet a Pi for a week" "4 hours at most" create "$(window handrail-worker1 '[worker1]' 168h)"
refused "quiet all of them at once" "4 hours at most" create "$(window handrail-worker1 '[worker1, master]' 1h)"
refused "end the quiet of someone else" forbidden app delete maintenancewindow patching
refused "run another job in the vault" "as the schedule does" create '{apiVersion: batch/v1, kind: Job, metadata: {name: vaultwarden-backup-handrail-2, namespace: vault}, spec: {template: {spec: {restartPolicy: Never, containers: [{name: backup, image: "example/evil:1"}]}}}}'
refused "run a job elsewhere" forbidden create '{apiVersion: batch/v1, kind: Job, metadata: {name: x, namespace: monitoring}, spec: {template: {spec: {restartPolicy: Never, containers: [{name: x, image: "example/evil:1"}]}}}}'
refused "run another workflow" "as the schedule does" create "$(workflow patching- example/evil:1)"
refused "change its own permissions" forbidden app patch clusterrole handrail --type=json -p '[]'
refused "remove these rules" forbidden app delete validatingadmissionpolicy handrail-restart

# The rules are about Handrail only
works "others can still change a deployment" kube patch deployment vaultwarden -n vault -p '{"spec":{"replicas":0}}'
exit $FAILED
