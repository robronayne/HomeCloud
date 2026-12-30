#!/bin/sh
# Copies the vault, checks the copy, encrypts it, and sends it to Garage and to AWS. The nightly
# run sends nothing if the vault is still the same as the last time.
# Runs in templates/backup.yaml, which sets the variables. See the Backups section of README.md
set -eu

work=/tmp/backup
data=$work/data
archive=$work/vaultwarden.tar.age
stamp=$(date +%F-%H%M)

fail() {
  echo "ERROR $1"
  exit 1
}

rm -rf "$work"
mkdir -p "$data"

# The database first: a file added meanwhile is then only extra
sqlite3 -readonly -cmd ".timeout 15000" /data/db.sqlite3 ".backup $data/db.sqlite3" ||
  fail "Could not copy the database"

# Never upload a copy that does not open
check=$(sqlite3 "$data/db.sqlite3" "PRAGMA integrity_check") || check="it does not open"
[ "$check" = ok ] || fail "The copy of the database is damaged: $check"
users=$(sqlite3 "$data/db.sqlite3" "SELECT count(*) FROM users") || users=0
[ "$users" -ge 1 ] || fail "The copy of the database has no accounts in it"
rm -f "$data/db.sqlite3-wal" "$data/db.sqlite3-shm"

# Not every vault has all of these. The website icons are left out
for item in /data/attachments /data/sends /data/rsa_key* /data/config.json; do
  if [ -e "$item" ]; then
    cp -R "$item" "$data/" || fail "Could not copy $item"
  fi
done

export AWS_EC2_METADATA_DISABLED=true AWS_MAX_ATTEMPTS=3
# The newer way to upload, which aws picks by itself, hangs forever behind the VPN's proxy
export AWS_CONFIG_FILE=$work/aws.conf
printf '[default]\ns3 =\n  preferred_transfer_client = classic\n' > "$AWS_CONFIG_FILE"

garage() {
  AWS_ACCESS_KEY_ID=$GARAGE_ACCESS_KEY AWS_SECRET_ACCESS_KEY=$GARAGE_SECRET_KEY \
    timeout 300 aws --endpoint-url "$GARAGE_URL" --region "$GARAGE_REGION" --cli-connect-timeout 20 "$@"
}

# What is in the vault, as one checksum. Signing in changes the database too, and the cluster
# does that all day, so those records do not count. A table that is new or unknown does count:
# better one backup too many than one too few
fingerprint() {
  same=$work/compare.sqlite3
  cp "$data/db.sqlite3" "$same" || return 1
  for change in "DELETE FROM devices" "DELETE FROM auth_requests" "DELETE FROM event" \
    "DELETE FROM twofactor_incomplete" "DELETE FROM sso_auth" "UPDATE twofactor SET last_used = 0"; do
    sqlite3 "$same" "$change" 2> /dev/null || true  # not every version has all of these
  done
  sqlite3 "$same" .dump > "$work/compare.txt" || return 1
  (cd "$data" && find . -type f ! -name db.sqlite3 -exec sha256sum {} + | sort -k 2) \
    >> "$work/compare.txt" || return 1
  # A new key or a new bucket needs a new backup as well
  echo "$AGE_RECIPIENT $AWS_TARGETS" >> "$work/compare.txt"
  sha256sum < "$work/compare.txt" | cut -d ' ' -f 1
  rm -f "$same" "$work/compare.txt"
}
now=$(fingerprint) || fail "Could not compare the vault with the last backup"

# Which places already have this. A place that failed is tried again the next night, and the
# others are left alone, or the same backup again would push out their older ones
name=vaultwarden-$stamp.tar.age
have=""
# The schedule puts a number at the end of the job's name. A job started by hand always sends
job=${JOB_NAME:-}
case ${job##*-} in
  "" | *[!0-9]*) ;;
  *)
    # The checksum of the last backup, its name in Garage, and the places it reached
    last=$(garage s3 cp --quiet "s3://$GARAGE_BUCKET/last-sent" - 2> /dev/null) || last=""
    read -r last_sum last_name last_places << EOT || true
$last
EOT
    if [ -n "$now" ] && [ "$last_sum" = "$now" ] &&
      garage s3api head-object --bucket "$GARAGE_BUCKET" --key "$last_name" > /dev/null 2>&1; then
      name=$last_name
      have=$last_places
    fi
    ;;
esac

has() {
  case " $have " in *" $1 "*) ;; *) return 1 ;; esac
}

missing=""
for place in garage $AWS_TARGETS; do
  has "$place" || missing="$missing $place"
done
if [ -z "$missing" ]; then
  echo "INFO Nothing changed since $name, so nothing was sent"
  rm -rf "$work"
  exit 0
fi

# Only the private key, which is not in the cluster, opens it again
tar -C "$data" -cf "$work/vaultwarden.tar" . || fail "Could not pack the files"
age --encrypt --recipient "$AGE_RECIPIENT" --output "$archive" "$work/vaultwarden.tar" ||
  fail "Could not encrypt the backup"
rm -rf "$data" "$work/vaultwarden.tar"
echo "INFO Packed $users accounts, $(stat -c %s "$archive") bytes"

# Garage does not keep old versions of a file, so each copy has its own name
# shellcheck disable=SC2329  # called through twice
to_garage() {
  garage s3api head-bucket --bucket "$GARAGE_BUCKET" > /dev/null 2>&1 ||
    garage s3api create-bucket --bucket "$GARAGE_BUCKET" > /dev/null || return 1
  garage s3 cp --no-progress "$archive" "s3://$GARAGE_BUCKET/$name" || return 1
  old=$(garage s3api list-objects-v2 --bucket "$GARAGE_BUCKET" --prefix vaultwarden- \
    --query "sort_by(Contents, &Key)[:-$GARAGE_KEEP].Key" --output text) || return 1
  for key in $old; do
    [ "$key" = None ] || garage s3 rm "s3://$GARAGE_BUCKET/$key" || return 1
  done
}

# AWS does keep old versions, so there the name is always the same. This key can only add
# shellcheck disable=SC2329  # called through twice
to_aws() {  # bucket, region
  timeout 300 aws --region "$2" --cli-connect-timeout 20 \
    s3 cp --no-progress "$archive" "s3://$1/vaultwarden/vaultwarden.tar.age"
}

# A short problem with the network should not cost a night
twice() {
  "$@" || { sleep 30; "$@"; }
}

sent() {  # place, name for the log
  echo "INFO Backup to $2 succeeded"
  have="$have $1"
}

# One that fails does not stop the others
failed=0
if has garage; then
  echo "INFO Garage already has this backup"
elif twice to_garage; then
  sent garage Garage
else
  echo "ERROR Backup to Garage failed"
  failed=1
fi

if [ -z "${AWS_ACCESS_KEY_ID:-}" ] || [ -z "${AWS_SECRET_ACCESS_KEY:-}" ]; then
  echo "ERROR There is no AWS key, so nothing was sent to AWS. See the README of the vaultwarden chart"
  failed=1
else
  for target in $AWS_TARGETS; do
    if has "$target"; then
      echo "INFO ${target%%=*} already has this backup"
    elif twice to_aws "${target#*=}" "${target%%=*}"; then
      sent "$target" "${target%%=*}"
    else
      echo "ERROR Backup to ${target%%=*} failed"
      failed=1
    fi
  done
fi

echo "$now $name $have" | garage s3 cp --quiet - "s3://$GARAGE_BUCKET/last-sent" ||
  echo "WARN Could not note what was sent, so the next run sends it again"

rm -rf "$work"
exit "$failed"
