#!/bin/bash
# Backs up one thing: copies it, checks the copy, encrypts it, and sends it to AWS in two regions.
# It sends nothing if nothing changed since the last time. Installed on the Pis and on the VM by
# Ansible, and started each night by a timer. By hand:
#   sudo systemctl start homecloud-backup@actual    # and read it with journalctl -u homecloud-backup@actual
#
# What to copy is in /etc/homecloud-backup/jobs/<name>, see backups/README.md. Prometheus sends an alert
# when a backup fails, or has not worked for 36 hours.
set -euo pipefail

NAME=${1:?"Usage: homecloud-backup <name>"}
CONFIG=${HOMECLOUD_BACKUP_CONFIG:-/etc/homecloud-backup}

# From settings: AGE_RECIPIENT, TARGETS, PREFIX, METRICS_DIR, STATE_DIR, WORK_DIR, MAX_MB, TOOLS_IMAGE
# shellcheck source=/dev/null
. "$CONFIG/settings"

# ------------------------------------------------------------------------------
# Report
# ------------------------------------------------------------------------------
size=""

# shellcheck disable=SC2329  # called when the script ends
report() {
  local result=$? now last
  rm -rf "$work"
  now=$(date +%s)
  last=$now
  if [[ $result != 0 ]]; then
    last=$(sed -n 's/^homecloud_backup_last_success_timestamp_seconds{.*} //p' "$METRICS" 2> /dev/null || true)
  fi
  {
    echo "homecloud_backup_success{backup=\"$TITLE\"} $((result == 0))"
    echo "homecloud_backup_last_run_timestamp_seconds{backup=\"$TITLE\"} $now"
    echo "homecloud_backup_last_success_timestamp_seconds{backup=\"$TITLE\"} ${last:-0}"
    if [[ -n $size ]]; then echo "homecloud_backup_size_bytes{backup=\"$TITLE\"} $size"; fi
  } > "$METRICS.new"
  chmod 644 "$METRICS.new"
  mv "$METRICS.new" "$METRICS"
}

fail() {
  echo "ERROR $1" >&2
  exit 1
}

# ------------------------------------------------------------------------------
# Tools for the jobs
# ------------------------------------------------------------------------------
is_sqlite() {
  [[ $(head -c 15 "$1" 2> /dev/null | tr -d '\0') == "SQLite format 3" ]]
}

# Copies a folder: source, name in the backup, and rsync options such as --exclude. A database
# that is in use cannot be copied like a file, so SQLite makes those copies, and checks them
# shellcheck disable=SC2329  # called by the jobs
copy_folder() {
  local source=$1 name=$2 file target staging check
  shift 2
  [[ -d $source ]] || fail "$source does not exist"
  mkdir -p "$data/$name"
  rsync --archive "$@" "$source/" "$data/$name/" || fail "Could not copy $source"
  while IFS= read -r -d '' target; do
    file=$source/${target#"$data/$name/"}
    is_sqlite "$file" || continue
    staging=$(mktemp -d "$work/sqlite.XXXXXX")
    chmod 711 "$work" "$WORK_DIR"
    chown "$(stat -c %u:%g "$file")" "$staging"
    # As the owner of the database, so SQLite never leaves files behind that the service
    # cannot open
    setpriv --reuid "$(stat -c %u "$file")" --regid "$(stat -c %g "$file")" --clear-groups \
      sqlite3 -cmd ".timeout 15000" "$file" ".backup '$staging/copy'" || fail "Could not copy the database $file"
    check=$(sqlite3 "$staging/copy" "PRAGMA integrity_check" 2>&1) || check="it does not open"
    [[ $check == ok ]] || fail "The database $file is damaged: $check"
    cat "$staging/copy" > "$target"
    rm -rf "$staging" "$target-wal" "$target-shm" "$target-journal"
  done < <(find "$data/$name" -type f ! -name '*-wal' ! -name '*-shm' ! -name '*-journal' -print0)
}

# What is in the copy, as one checksum. A database counts by its contents: the file itself can
# differ when nothing in it does
# shellcheck disable=SC2329  # a job can replace it
fingerprint() {
  (
    cd "$data"
    find . -type f -print0 | sort -z | while IFS= read -r -d '' file; do
      if is_sqlite "$file"; then
        echo "$file $(sqlite3 -readonly "$file" .dump | sha256sum)"
      else
        sha256sum "$file"
      fi
    done
    # A new key or a new bucket needs a new backup as well
    echo "$AGE_RECIPIENT $TARGETS"
  ) | sha256sum | cut -d ' ' -f 1
}

# ------------------------------------------------------------------------------
# Start
# ------------------------------------------------------------------------------
# From the job: TITLE, collect(), ALWAYS_CHANGED=yes if it is different every time anyway, and
# its own fingerprint() if the one above does not suit it
ALWAYS_CHANGED=no
# shellcheck source=/dev/null
. "$CONFIG/jobs/$NAME"

METRICS="$METRICS_DIR/backup-$NAME.prom"
STATE="$STATE_DIR/$NAME"
umask 077
mkdir -p "$WORK_DIR" "$STATE_DIR"

# One at a time, on the whole machine
exec 9> "$STATE_DIR/lock"
flock --wait 3600 9 || fail "Another backup has been running for an hour"

work=$(mktemp -d "$WORK_DIR/$NAME.XXXXXX")
data=$work/data
mkdir "$data"
trap report EXIT

# ------------------------------------------------------------------------------
# Copy
# ------------------------------------------------------------------------------
collect
[[ -n $(find "$data" -type f -print -quit) ]] || fail "There was nothing to back up"

megabytes=$(du -sm "$data" | cut -f 1)
if ((megabytes > MAX_MB)); then
  fail "It is $megabytes MB, and the limit is $MAX_MB. Five copies of it in two regions cost money, so raise the limit on purpose"
fi

now=$(fingerprint)
have=""
if [[ $ALWAYS_CHANGED != yes && -f $STATE ]]; then
  # The checksum of the last backup, and the places it reached
  read -r last_sum last_places < "$STATE" || true
  if [[ $last_sum == "$now" ]]; then have=" ${last_places:-} "; fi
fi

missing=""
for target in $TARGETS; do
  [[ $have == *" $target "* ]] || missing="$missing $target"
done
if [[ -z $missing ]]; then
  echo "INFO Nothing changed, so nothing was sent"
  exit 0
fi

# ------------------------------------------------------------------------------
# Encrypt and send
# ------------------------------------------------------------------------------
# Only the private key, which is on neither the Pis nor the VM, opens it again
archive=$work/$NAME.tar.age
tar -C "$data" -czf - . | age --encrypt --recipient "$AGE_RECIPIENT" --output "$archive"
rm -rf "$data"
size=$(stat -c %s "$archive")

[[ -r $CONFIG/aws ]] || fail "There is no AWS key in $CONFIG/aws, so nothing was sent. See backups/README.md"
set -a
# shellcheck source=/dev/null
. "$CONFIG/aws"
set +a
export AWS_EC2_METADATA_DISABLED=true AWS_MAX_ATTEMPTS=3

# AWS keeps the 4 versions before this one, so the name is always the same. The key can only add
upload() {  # region, bucket
  local options=(--region "$1" --cli-connect-timeout 20 s3 cp --no-progress)
  if command -v aws > /dev/null; then
    timeout 1800 aws "${options[@]}" "$archive" "s3://$2/$PREFIX/$NAME.tar.age"
  else
    timeout 1800 docker run --rm --user 0:0 --volume "$work:/work:ro" --env HOME=/tmp \
      --env AWS_ACCESS_KEY_ID --env AWS_SECRET_ACCESS_KEY --env AWS_EC2_METADATA_DISABLED --env AWS_MAX_ATTEMPTS \
      "$TOOLS_IMAGE" aws "${options[@]}" "/work/$NAME.tar.age" "s3://$2/$PREFIX/$NAME.tar.age"
  fi
}

# One region that fails does not stop the other, and is tried again the next night
failed=0
for target in $missing; do
  region=${target%%=*}
  # A short problem with the network should not cost a night
  if upload "$region" "${target#*=}" || { sleep "${RETRY_AFTER:-30}"; upload "$region" "${target#*=}"; }; then
    echo "INFO Backup to $region succeeded, $size bytes"
    have="$have $target"
  else
    echo "ERROR Backup to $region failed" >&2
    failed=1
  fi
done
echo "$now $have" > "$STATE"
exit "$failed"
