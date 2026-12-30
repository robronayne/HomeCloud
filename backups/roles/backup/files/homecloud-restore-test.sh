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
# From the job: TITLE, DUMP, IMAGE or nothing, QUERY, and MAX_AGE_HOURS
MAX_AGE_HOURS=36
IMAGE=""
# shellcheck source=/dev/null
. "$CONFIG/restore-tests/$NAME"

METRICS="$METRICS_DIR/restore-test-$NAME.prom"
umask 077
mkdir -p "$WORK_DIR"
chmod 711 "$WORK_DIR"  # PostgreSQL has to pass through it
work=$(mktemp -d "$WORK_DIR/restore-$NAME.XXXXXX")
container=homecloud-restore-test-$NAME
rows=""

# shellcheck disable=SC2329  # called when the script ends
report() {
  local result=$? now last
  if [[ -n $IMAGE ]]; then
    docker rm --force --volumes "$container" > /dev/null 2>&1 || true
  elif [[ -f $work/db/postmaster.pid ]]; then
    as_postgres "$bin/pg_ctl" -D "$work/db" -m immediate stop > /dev/null 2>&1 || true
  fi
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

as_postgres() {
  # Not in the folder it was started in, which this user may not open
  (cd / && setpriv --reuid postgres --regid postgres --init-groups "$@")
}

# DUMP can be a pattern, such as /var/backups/homecloud/surf_analytics-*.dump
newest=""
for file in $DUMP; do
  if [[ -f $file && ( -z $newest || $file -nt $newest ) ]]; then newest=$file; fi
done
[[ -n $newest ]] || fail "There is no dump at $DUMP"
age=$((($(date +%s) - $(stat -c %Y "$newest")) / 3600))
((age <= MAX_AGE_HOURS)) || fail "The newest dump, $newest, is $age hours old"

# ------------------------------------------------------------------------------
# Start an empty database
# ------------------------------------------------------------------------------
# Neither one can be reached over the network, so nothing can mistake it for the real one
if [[ -n $IMAGE ]]; then
  docker rm --force --volumes "$container" > /dev/null 2>&1 || true
  docker run --detach --name "$container" --network none --memory 768m --shm-size 128m \
    --env POSTGRES_PASSWORD=throwaway --env POSTGRES_DB=restored "$IMAGE" > /dev/null
  sql() { docker exec --interactive "$container" psql -h 127.0.0.1 -U postgres -d restored -X -q -At "$@"; }
else
  # The newest version on this machine
  bin=$(find /usr/lib/postgresql -maxdepth 2 -name bin | sort -V | tail -n 1)
  [[ -n $bin ]] || fail "PostgreSQL is not installed"
  chmod 711 "$work"
  mkdir "$work/db"
  chown postgres:postgres "$work/db"
  as_postgres "$bin/initdb" -D "$work/db" --auth trust > /dev/null
  as_postgres "$bin/pg_ctl" -D "$work/db" -l "$work/db/log" -w \
    -o "-c listen_addresses='' -c unix_socket_directories=$work/db" start > /dev/null
  as_postgres "$bin/createdb" -h "$work/db" restored
  sql() { as_postgres "$bin/psql" -h "$work/db" -d restored -X -q -At "$@"; }
fi

ready=no
for _ in $(seq 60); do
  if sql -c "SELECT 1" > /dev/null 2>&1; then ready=yes; break; fi
  sleep 2
done
[[ $ready == yes ]] || fail "The throwaway database did not start"

# ------------------------------------------------------------------------------
# Restore, and count
# ------------------------------------------------------------------------------
echo "INFO Restoring $newest"
if [[ $(head -c 5 "$newest") == PGDMP ]]; then
  # Owners and rights belong to users that do not exist here
  as_postgres "$bin/pg_restore" --no-owner --no-privileges -f - < "$newest" > "$work/dump.sql"
else
  # Immich's own instructions make this change, or its search indexes cannot be created
  sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/" \
    "$newest" > "$work/dump.sql"
fi
sql -v ON_ERROR_STOP=1 < "$work/dump.sql" > /dev/null || fail "The dump could not be restored"
rows=$(sql -c "$QUERY") || { rows=""; fail "The rows could not be counted"; }
[[ $rows =~ ^[0-9]+$ ]] || { rows=""; fail "The count is not a number"; }
((rows > 0)) || fail "The restored database is empty"
echo "INFO It works, with $rows rows"
