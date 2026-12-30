#!/bin/bash
# Updates Ubuntu, Docker and everything else that apt installed on this VM. Installed by the
# patching Ansible role, and run on the first Sunday of each month, or by hand:
#   sudo systemctl start homecloud-patch    # and read it with journalctl -u homecloud-patch
#
# The containers are not updated here, homecloud-update does that. They stop for a minute when
# there is a new Docker. The kernel is not here either: it is part of WSL, see
# vm/scripts/start_servers.ps1.
set -euo pipefail

METRICS=${METRICS_DIR:?}/patch.prom
WAIT=${WAIT_SECONDS:-600}

report() {
  local result=$? now last
  now=$(date +%s)
  last=$now
  if [[ $result != 0 ]]; then
    last=$(sed -n 's/^homecloud_patch_last_success_timestamp_seconds //p' "$METRICS" 2> /dev/null || true)
  fi
  {
    echo "homecloud_patch_success $((result == 0))"
    echo "homecloud_patch_last_success_timestamp_seconds ${last:-0}"
  } > "$METRICS.new"
  chmod 644 "$METRICS.new"
  mv "$METRICS.new" "$METRICS"
}
trap report EXIT

# Containers that do not run as they should. Those that you stopped yourself show up both before
# and after, so they do not count
broken() {
  docker ps --all --format '{{.Names}}: {{.Status}}' |
    grep -E ': (Restarting|Exited|Dead|Created)|\(unhealthy\)|\(health: starting\)' | cut -d : -f 1 | sort || true
}

# ------------------------------------------------------------------------------
# A copy from before
# ------------------------------------------------------------------------------
if [[ -x /usr/local/sbin/homecloud-config-history ]]; then
  /usr/local/sbin/homecloud-config-history "Before the monthly updates" || echo "WARN Could not commit the settings first"
fi
before=$(broken)

# ------------------------------------------------------------------------------
# Update
# ------------------------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
options=(-y -q -o DPkg::Lock::Timeout=900 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
# Finishes what a power cut may have interrupted
dpkg --configure -a --force-confdef --force-confold
apt-get "${options[@]}" -o Acquire::Retries=5 --error-on=any update
apt-get "${options[@]}" -o Acquire::Retries=5 full-upgrade
apt-get "${options[@]}" autoremove
apt-get clean

# ------------------------------------------------------------------------------
# Check
# ------------------------------------------------------------------------------
start=$SECONDS
until docker info > /dev/null 2>&1 && missing=$(comm -13 <(echo "$before") <(broken)) && [[ -z $missing ]]; do
  if ((SECONDS - start >= WAIT)); then
    echo "ERROR These do not run as they should: ${missing:-Docker itself}" >&2
    exit 1
  fi
  sleep 10
done
echo "INFO Everything is up to date, and every container runs"
