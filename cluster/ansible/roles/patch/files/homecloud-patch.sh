#!/bin/bash
# Updates this Pi: the packages of Raspberry Pi OS, and k3s. Installed by the patch Ansible role.
# The monthly Argo workflow uses it over SSH, and patch.yaml does the same by hand.
#
#   homecloud-patch run all v1.37.4+k3s1    updates everything now. Does not restart the Pi
#   homecloud-patch run k3s v1.37.4+k3s1    only k3s
#
# The key of the workflow can only ask for these, as one piece of text, see "request" below:
#   start all v1.37.4+k3s1    does the first one in the background, since the connection may drop
#   start k3s v1.37.4+k3s1
#   status                    prints "running", "ok" or "failed", and which start of the Pi this is
#   restart                   restarts the Pi
set -euo pipefail

STATE=/var/lib/homecloud/patch
METRICS=/var/lib/homecloud/metrics/patch.prom
# In memory, so it is gone after a restart, which is just when it is no longer true
RESTART_METRICS=/run/homecloud-metrics/restart.prom
UNIT=homecloud-patch-run
K3S=/usr/local/bin/k3s
RELEASES=${K3S_RELEASES:-https://github.com/k3s-io/k3s/releases/download}
VERSION='v[0-9]+\.[0-9]+\.[0-9]+\+k3s[0-9]+'

fail() {
  echo "ERROR $1" >&2
  exit 1
}

report() {
  local result=$? now last
  now=$(date +%s)
  last=$now
  if [[ $result != 0 ]]; then
    last=$(sed -n 's/^homecloud_patch_last_success_timestamp_seconds //p' "$METRICS" 2> /dev/null || true)
  fi
  # k3s alone does not count as patching the Pi
  if [[ $result != 0 || $1 == all ]]; then
    {
      echo "homecloud_patch_success $((result == 0))"
      echo "homecloud_patch_last_success_timestamp_seconds ${last:-0}"
    } > "$METRICS.new"
    chmod 644 "$METRICS.new"
    mv "$METRICS.new" "$METRICS"
  fi
  if ((result == 0)); then echo ok > "$STATE/result"; else echo failed > "$STATE/result"; fi
}

# ------------------------------------------------------------------------------
# k3s
# ------------------------------------------------------------------------------
number() {  # v1.37.4+k3s1 -> 1037004001, to compare two versions
  local a b c d
  IFS=. read -r a b c d <<< "$(sed -E 's/^v//; s/\+k3s/./' <<< "$1")"
  echo $((a * 1000000000 + b * 1000000 + c * 1000 + d))
}

update_k3s() {
  local wanted=$1 now service folder arch=arm64
  [[ -x $K3S ]] || return 0  # The postgres Pi has none
  [[ $wanted =~ ^$VERSION$ ]] || fail "$wanted is not a version of k3s"
  now=$("$K3S" --version | grep -oE "$VERSION" | head -n 1)
  if (($(number "$now") >= $(number "$wanted"))); then
    echo "INFO k3s stays at $now"
    return 0
  fi
  # Kubernetes only supports going up by one minor version at a time
  if (($(number "$wanted") / 1000000 > $(number "$now") / 1000000 + 1)); then
    fail "k3s cannot go from $now to $wanted at once. Take each minor version in turn"
  fi
  service=k3s-agent
  if [[ -f /etc/systemd/system/k3s.service ]]; then service=k3s; fi

  echo "INFO Updating k3s from $now to $wanted"
  folder=$(mktemp -d /usr/local/bin/.k3s.XXXXXX)
  # shellcheck disable=SC2064  # the name as it is now
  trap "rm -rf '$folder'" RETURN
  if ! curl -fsSL --retry 5 --retry-all-errors -o "$folder/k3s" "$RELEASES/${wanted/+/%2B}/k3s-$arch" ||
    ! curl -fsSL --retry 5 --retry-all-errors -o "$folder/sums" "$RELEASES/${wanted/+/%2B}/sha256sum-$arch.txt"; then
    fail "Could not download k3s $wanted"
  fi
  [[ $(sha256sum "$folder/k3s" | cut -d ' ' -f 1) == "$(awk -v name="k3s-$arch" '$2 == name {print $1}' "$folder/sums")" ]] ||
    fail "The download of k3s $wanted has the wrong checksum"
  chmod 755 "$folder/k3s"
  if [[ $service == k3s ]]; then
    k3s etcd-snapshot save --name before-patching > /dev/null || fail "Could not copy the database of k3s"
    k3s etcd-snapshot prune --name before-patching --snapshot-retention 3 > /dev/null || echo "WARN Could not delete the older copies"
  fi
  # To go back by hand: move it over the new one and restart the service
  cp -p "$K3S" "$STATE/k3s-before"
  mv "$folder/k3s" "$K3S"
  systemctl restart "$service" || fail "k3s did not start with $wanted"
}

# ------------------------------------------------------------------------------
# Raspberry Pi OS
# ------------------------------------------------------------------------------
update_packages() {
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
  local options=(-y -q -o DPkg::Lock::Timeout=900 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
  # Finishes what a power cut may have interrupted
  dpkg --configure -a --force-confdef --force-confold
  apt-get "${options[@]}" -o Acquire::Retries=5 --error-on=any update
  apt-get "${options[@]}" -o Acquire::Retries=5 full-upgrade
  apt-get "${options[@]}" autoremove
  apt-get clean
  echo "homecloud_restart_required 1" > "$RESTART_METRICS.new"
  chmod 644 "$RESTART_METRICS.new"
  mv "$RESTART_METRICS.new" "$RESTART_METRICS"
}

run() {
  local what=$1 version=$2
  mkdir -p "$STATE"
  exec 9> "$STATE/lock"
  flock --nonblock 9 || fail "This Pi is being patched already"
  echo running > "$STATE/result"
  # shellcheck disable=SC2064  # the value as it is now
  trap "report $what" EXIT
  # k3s first, so that a problem with it shows before anything else has changed
  update_k3s "$version"
  if [[ $what == all ]]; then update_packages; fi
}

# ------------------------------------------------------------------------------
# What the key of the workflow may ask for
# ------------------------------------------------------------------------------
# Only if systemd says so. While systemd itself is being updated, systemctl fails for a few seconds
# without an answer, and that does not mean that the patching has stopped
stopped() {
  # Not with =~, which would replace the BASH_REMATCH that "request" still needs
  case $(systemctl is-active "$UNIT" 2> /dev/null || true) in
    inactive | failed) return 0 ;;
    *) return 1 ;;
  esac
}

request() {
  local text=$1
  if [[ $text =~ ^start\ (all|k3s)\ ($VERSION)$ ]]; then
    mkdir -p "$STATE"
    if ! stopped; then fail "This Pi is being patched already"; fi
    echo running > "$STATE/result"
    systemd-run --quiet --collect --unit "$UNIT" /usr/local/sbin/homecloud-patch run "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    echo started
  elif [[ $text == status ]]; then
    local result
    result=$(cat "$STATE/result" 2> /dev/null || echo none)
    # A power cut in the middle leaves "running" behind
    if [[ $result == running ]] && stopped; then
      result=$(cat "$STATE/result")
      if [[ $result == running ]]; then result=failed; fi
    fi
    echo "$result $(cat /proc/sys/kernel/random/boot_id)"
  elif [[ $text == restart ]]; then
    # In a moment, so that this answer still gets out
    systemd-run --quiet --collect --on-active=3 systemctl reboot
    echo restarting
  else
    fail "This key can only start the patching, ask how it went, and restart the Pi"
  fi
}

case ${1:-} in
  run)
    [[ ${2:-} == all || ${2:-} == k3s ]] || fail "Say what to update: all or k3s"
    run "$2" "${3:?Say which version of k3s}"
    ;;
  request) request "${2:-}" ;;
  *) sed -n '2,14s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
