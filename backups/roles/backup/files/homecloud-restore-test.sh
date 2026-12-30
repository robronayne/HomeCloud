#!/bin/bash
# Restores the newest dump of a database into a throwaway one, counts the rows, and removes it
# again. A backup that nobody has restored is only a guess. Installed by Ansible, and started once
# a month by a timer. By hand:
#   sudo systemctl start homecloud-restore-test@immich
#
# What to restore is in /etc/homecloud-backup/restore-tests/<name>, see backups/README.md.
# Prometheus sends an alert when a test fails, or has not worked for 40 days.
set -euo pipefail

NAME=${1:?"Usage: homecloud-restore-test <name>"}
CONFIG=${HOMECLOUD_BACKUP_CONFIG:-/etc/homecloud-backup}

# shellcheck source=/dev/null
. "$CONFIG/settings"
# From the job: TITLE, DUMP, IMAGE, QUERY, and MAX_AGE_HOURS
MAX_AGE_HOURS=36
# shellcheck source=/dev/null
. "$CONFIG/restore-tests/$NAME"

METRICS="$METRICS_DIR/restore-test-$NAME.prom"
umask 077
mkdir -p "$WORK_DIR"
work=$(mktemp -d "$WORK_DIR/restore-$NAME.XXXXXX")
container=homecloud-restore-test-$NAME
rows=""

# shellcheck disable=SC2329  # called when the script ends
report() {
  local result=$? now last
  docker rm --force --volumes "$container" > /dev/null 2>&1 || true
  rm -rf "$work"
  now=$(date +%s)
  last=$now
  if [[ $result != 0 ]]; then
    last=$(sed -n 's/^homecloud_restore_test_last_success_timestamp_seconds{.*} //p' "$METRICS" 2> /dev/null || true)
  fi
  {
    echo "homecloud_restore_test_success{test=\"$TITLE\"} $((result == 0))"
    echo "homecloud_restore_test_last_run_timestamp_seconds{test=\"$TITLE\"} $now"
    echo "homecloud_restore_test_last_success_timestamp_seconds{test=\"$TITLE\"} ${last:-0}"
    if [[ -n $rows ]]; then echo "homecloud_restore_test_rows{test=\"$TITLE\"} $rows"; fi
  } > "$METRICS.new"
  chmod 644 "$METRICS.new"
  mv "$METRICS.new" "$METRICS"
}
trap report EXIT

fail() {
  echo "ERROR $1" >&2
  exit 1
}

[[ -f $DUMP ]] || fail "There is no dump at $DUMP"
age=$((($(date +%s) - $(stat -c %Y "$DUMP")) / 3600))
((age <= MAX_AGE_HOURS)) || fail "The newest dump, $DUMP, is $age hours old"

# ------------------------------------------------------------------------------
# Start an empty database
# ------------------------------------------------------------------------------
# It cannot be reached over the network, so nothing can mistake it for the real one
docker rm --force --volumes "$container" > /dev/null 2>&1 || true
docker run --detach --name "$container" --network none --memory 768m --shm-size 128m \
  --env POSTGRES_PASSWORD=throwaway --env POSTGRES_DB=restored "$IMAGE" > /dev/null
sql() { docker exec --interactive "$container" psql -h 127.0.0.1 -U postgres -d restored -X -q -At "$@"; }

ready=no
for _ in $(seq 60); do
  if sql -c "SELECT 1" > /dev/null 2>&1; then ready=yes; break; fi
  sleep 2
done
[[ $ready == yes ]] || fail "The throwaway database did not start"

# ------------------------------------------------------------------------------
# Restore, and count
# ------------------------------------------------------------------------------
echo "INFO Restoring $DUMP"
# Immich's own instructions make this change, or its search indexes cannot be created
sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/" \
  "$DUMP" > "$work/dump.sql"
sql -v ON_ERROR_STOP=1 < "$work/dump.sql" > /dev/null || fail "The dump could not be restored"
rows=$(sql -c "$QUERY") || { rows=""; fail "The rows could not be counted"; }
[[ $rows =~ ^[0-9]+$ ]] || { rows=""; fail "The count is not a number"; }
((rows > 0)) || fail "The restored database is empty"
echo "INFO It works, with $rows rows"
