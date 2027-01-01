#!/bin/bash
# One step of the monthly patching. Runs in templates/cronworkflow.yaml, which sets the variables
# and keeps each pod off the Pi it works on. The work on the Pi is done by homecloud-patch, see
# cluster/ansible/roles/patch.
set -euo pipefail

WINDOW=monthly-patching
export HOME=/tmp

say() { echo "$(date +%T) $*"; }
fail() {
  say "ERROR $*" >&2
  exit 1
}

# Prometheus is away while its own Pi is updated, so this tells the VM that the cluster is alive
heartbeat() {
  [[ -n ${HEARTBEAT_URL:-} ]] || return 0
  curl -fsS --max-time 5 -o /dev/null -X POST "$HEARTBEAT_URL" 2> /dev/null || true
}

# Tries something until it works: how many seconds, what it is, and the command
wait_for() {
  local seconds=$1 what=$2 start=$SECONDS
  shift 2
  until "$@"; do
    ((SECONDS - start < seconds)) || fail "Gave up after $((seconds / 60)) minutes: $what"
    heartbeat
    sleep "${POLL_SECONDS:-10}"
  done
}

on_pi() {  # address, request
  ssh -i /ssh/key -o UserKnownHostsFile=/ssh/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes \
    -o ConnectTimeout=10 -o ServerAliveInterval=10 -o LogLevel=ERROR "patch@$1" "$2"
}

# ------------------------------------------------------------------------------
# On one Pi
# ------------------------------------------------------------------------------
finished() {  # address. The Pi can be out of reach for a while, when k3s restarts
  local answer
  answer=$(on_pi "$1" status 2> /dev/null) || return 1
  case $answer in
    "ok "*) return 0 ;;
    "running "*) return 1 ;;
    *) fail "The patching of $1 failed. On that Pi, read: journalctl -u homecloud-patch-run" ;;
  esac
}

update() {  # address, all or k3s
  [[ $(on_pi "$1" "start $2 $K3S_VERSION") == started ]] || fail "$1 did not start"
  wait_for 3600 "updating $1" finished "$1"
}

restarted() {  # address, how it answered before
  local answer
  answer=$(on_pi "$1" status 2> /dev/null) || return 1
  [[ ${answer##* } != "${2##* }" ]]
}

restart() {
  local before
  before=$(on_pi "$1" status)
  on_pi "$1" restart > /dev/null || true  # The connection can end before the answer
  wait_for 900 "restarting $1" restarted "$1" "$before"
}

# ------------------------------------------------------------------------------
# In Kubernetes
# ------------------------------------------------------------------------------
# These say why not, but only in the log, since the API is away when the master restarts
api_ready() { kubectl get --raw /readyz > /dev/null 2>&1; }

drained() {
  kubectl drain "$1" --ignore-daemonsets --delete-emptydir-data --force --timeout=5m
}

node_ready() {
  kubectl wait --for=condition=Ready "node/$1" --timeout=5s > /dev/null 2>&1
}

# Cilium decides what the pods may reach, and a new kernel means that Falco builds its module again
guards_ready() {
  local name
  # One that is missing counts as not ready, so leaving one out has to be said in the values
  for name in $GUARDS; do
    kubectl wait --for=condition=Ready pod -A -l "app.kubernetes.io/name=$name" \
      --field-selector "spec.nodeName=$1" --timeout=5s > /dev/null 2>&1 || return 1
  done
}

update_node() {  # name, address
  say "Moving the services away from $1"
  wait_for 900 "moving the services away from $1" drained "$1"
  say "Updating $1"
  update "$2" all
  say "Restarting $1"
  restart "$2"
  wait_for 600 "the API" api_ready
  wait_for 600 "Kubernetes on $1" node_ready "$1"
  kubectl uncordon "$1"
  wait_for 1200 "Cilium and Falco on $1" guards_ready "$1"
  say "$1 is done"
}

# ------------------------------------------------------------------------------
# Checks
# ------------------------------------------------------------------------------
query() {
  curl -fsS --max-time 20 --get --data-urlencode "query=$1" "$PROMETHEUS_URL/api/v1/query" | jq -r '.data.result'
}

check() {
  local alerts backup age wrong=0
  # Of an earlier run that ended badly
  kubectl get nodes -o json | jq -e 'all(.items[]; .spec.unschedulable != true and any(.status.conditions[]; .type == "Ready" and .status == "True"))' > /dev/null ||
    { say "ERROR Not every Pi is ready for work:" >&2; kubectl get nodes >&2; wrong=1; }
  alerts=$(query 'ALERTS{alertstate="firing", severity="critical"}') || fail "Prometheus does not answer"
  if [[ $(jq length <<< "$alerts") != 0 ]]; then
    say "ERROR There are critical alerts: $(jq -r '[.[].metric.alertname] | unique | join(", ")' <<< "$alerts")" >&2
    wrong=1
  fi
  while IFS= read -r backup; do
    [[ -n $backup ]] || continue
    age=$(query "time() - max(homecloud_backup_last_success_timestamp_seconds{backup=\"$backup\"})" | jq -r '.[0].value[1] // "never" | split(".")[0]')
    if [[ $age == never ]] || ((age > 36 * 3600)); then
      say "ERROR There is no $backup from the last 36 hours" >&2
      wrong=1
    fi
  done <<< "$BACKUPS"
  ((wrong == 0)) || fail "Nothing was changed. It tries again next month, or start it by hand once this is solved"
  say "Everything is fine, so the patching can start"
}

# A sample from after the restart, or the value would be from before it
database_up() {
  [[ $(query 'min_over_time(pg_up[1m]) and time() - timestamp(pg_up) < 60' 2> /dev/null | jq -r '.[0].value[1] // 0') == 1 ]]
}

services_ready() {
  kubectl get deployments,statefulsets -A -o json |
    jq -r '.items[] | select((.spec.replicas // 1) > (.status.availableReplicas // .status.readyReplicas // 0)) | "\(.metadata.namespace)/\(.metadata.name)"' > /tmp/missing || return 1
  [[ ! -s /tmp/missing ]]
}

lockdown_tested() {  # namespace, name, when it was asked for
  local tested result
  read -r tested result <<< "$(kubectl get vpnegress -n "$1" "$2" -o jsonpath='{.status.testedAt} {.status.result}')"
  # Without a time, the test has not run yet, and only the result is there
  [[ $tested == *T*Z ]] || return 1
  (($(jq -n --arg time "$tested" '$time | fromdateiso8601') >= $3)) || return 1
  [[ $result != Leak ]] || fail "Pods in $1 can get around the VPN. Run: kubectl describe vpnegress -n $1"
  # Inconclusive means that the VPN is not back yet
  [[ $result == Safe ]]
}

verify() {
  local namespace name start
  wait_for 1200 "every service to come back" services_ready
  say "Every service is back. Testing the VPN lockdown"
  start=$(date +%s)
  kubectl get vpnegress -A -o jsonpath='{range .items[*]}{.metadata.namespace} {.metadata.name}{"\n"}{end}' > /tmp/lockdowns
  while read -r namespace name; do
    kubectl patch vpnegress -n "$namespace" "$name" --subresource=status --type=merge -p '{"status":{"testedAt":null}}'
  done < /tmp/lockdowns
  while read -r namespace name; do
    wait_for 2400 "the lockdown test of $namespace" lockdown_tested "$namespace" "$name" "$start"
    say "$namespace is safe"
  done < /tmp/lockdowns
}

open_window() {
  kubectl delete maintenancewindow "$WINDOW" --ignore-not-found
  jq -n --arg name "$WINDOW" --arg machines "$MACHINES" --arg duration "$WINDOW_DURATION" '{
    apiVersion: "homecloud.internal/v1alpha1", kind: "MaintenanceWindow", metadata: {name: $name},
    spec: {machines: ($machines | split(" ")), duration: $duration, reason: "Monthly patching"}}' | kubectl create -f -
}

case $1 in
  check) check ;;
  open) open_window ;;
  # The API has to be the newest part of Kubernetes, so the master gets a new k3s before the rest
  k3s)
    update "$2" k3s
    wait_for 600 "the API" api_ready
    ;;
  node) update_node "$2" "$3" ;;
  database)
    update "$2" all
    restart "$2"
    wait_for 900 "PostgreSQL" database_up
    ;;
  verify) verify ;;
  close) wait_for 600 "closing the maintenance window" kubectl delete maintenancewindow "$WINDOW" --ignore-not-found ;;
  *) fail "Unknown step: $1" ;;
esac
