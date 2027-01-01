#!/bin/bash
# What the buttons of Handrail can do on this VM, and nothing else. Installed by the handrail
# Ansible role. The key of Handrail starts only this, with what was asked for as one piece of text:
#
#   restart-container <name>    restarts one of the containers in /etc/homecloud/handrail-containers
#   container-state <name>      prints how it is, such as "running" or "healthy"
#   container-logs <name>       its newest lines
#   backup <job>                starts a backup of this machine
#   backup-logs <job>           the newest lines of that backup
#   logs update|patch           the newest lines of one of these
#   update                      deploys what is on main, as every night
#   patch                       updates Ubuntu and Docker, as every month
#   backup-state <job>, update-state, patch-state    print "running", "ok" or "failed"
#   restore-test <name>         puts the newest backup back into an empty database, to see that it works
#   restore-test-state <name>, restore-test-logs <name>    how that went
#   vpn-address                 the address that the downloads have on the internet, and the one of the VM
#   set-vpn-key                 reads a new ProtonVPN key for the downloads
#   set-backup-key              reads a new AWS key for the backups of this machine, as two lines
#   set-photos-key              the same for the photos and documents
set -Eeuo pipefail

JOBS=/etc/homecloud-backup/jobs
AWS_KEY=/etc/homecloud-backup/aws
STACKS=${HOMECLOUD_STACKS:-/opt/homecloud/stacks}
CONTAINERS=/etc/homecloud/handrail-containers

# ------------------------------------------------------------------------------
# The log of this machine. Fluent Bit sends it to Loki, beside the log of Handrail itself
# ------------------------------------------------------------------------------
BROKE=''
# What "fail" ends with, which has written its reason already
REFUSED=3

# In one line of JSON. Nothing that arrives on stdin, such as a key, is ever in it
write_log() {
  local text request
  text=$(printf '%s' "${2:0:400}" | tr '\n\t' '  ' | tr -d '\000-\037')
  request=$(printf '%s' "${REQUEST:0:150}" | tr '\n\t' '  ' | tr -d '\000-\037')
  text=${text//\\/\\\\}
  request=${request//\\/\\\\}
  logger -t homecloud-handrail -p "user.$1" -- \
    "{\"level\":\"$1\",\"event\":\"host.$3\",\"message\":\"${text//\"/\\\"}\",\"request\":\"${request//\"/\\\"}\",\"exit\":$4,\"seconds\":$SECONDS}" 2> /dev/null || true
}

# What only reads is asked all the time, so it is written down when it fails
ended() {
  if [[ $1 != 0 && $1 != "$REFUSED" ]]; then
    write_log err "${REQUEST:-nothing} ended with $1. ${BROKE:-It said why on its output}" failed "$1"
  elif [[ $1 == 0 ]]; then
    case $REQUEST in
      vpn-address | logs\ * | *-state* | *-logs\ *) ;;
      *) write_log info "$REQUEST worked" "done" 0 ;;
    esac
  fi
}

REQUEST=${1:-}
trap 'BROKE="Line $LINENO: $BASH_COMMAND"' ERR
trap 'ended $?' EXIT

fail() {
  write_log err "${REQUEST:-nothing} was refused or failed: $1" failed "$REFUSED"
  echo "ERROR $1" >&2
  exit "$REFUSED"
}

# "Job" is there from the moment that something was asked to start
unit_state() {
  local ActiveState='' Result='' Job='' line
  while read -r line; do
    case $line in
      ActiveState=*) ActiveState=${line#*=} ;;
      Result=*) Result=${line#*=} ;;
      Job=*) Job=${line#*=} ;;
    esac
  done < <(systemctl show "$1" -p ActiveState -p Result -p Job)
  if [[ $ActiveState =~ ^(activating|active|reloading|deactivating)$ || ${Job:-0} != 0 ]]; then
    echo running
  elif [[ $Result == success && $ActiveState == inactive ]]; then
    echo ok
  else
    echo failed
  fi
}

start_unit() {
  if [[ $(unit_state "$1") == running ]]; then fail "It is running already"; fi
  systemctl reset-failed "$1" 2> /dev/null || true
  systemctl start --no-block "$1"
  echo started
}

backup_unit() {
  if [[ ! -f $JOBS/$1 ]]; then fail "This machine has no backup named $1"; fi
  echo "homecloud-backup@$1.service"
}

restore_test_unit() {
  if [[ ! -f /etc/homecloud-backup/restore-tests/$1 ]]; then fail "This machine has no test named $1"; fi
  echo "homecloud-restore-test@$1.service"
}

container() {
  if ! grep -qxF -- "$1" "$CONTAINERS"; then fail "$1 cannot be restarted from here"; fi
}

# Two lines from the other end, so that a key is never in a list of processes or a log
read_aws_key() {
  { IFS= read -r id && IFS= read -r secret; } || fail "The key did not arrive"
  [[ $id =~ ^AKIA[A-Z0-9]{16}$ && $secret =~ ^[A-Za-z0-9/+]{40}$ ]] || fail "That is not an AWS key"
}

set_backup_key() {
  local id secret
  [[ -f $AWS_KEY ]] || fail "This machine sends no backups to AWS"
  read_aws_key
  (umask 077 && printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "$id" "$secret" > "$AWS_KEY.new")
  mv "$AWS_KEY.new" "$AWS_KEY"
  echo "The backups of this machine use the new key"
}

# Replaces the value of a line that is there. The file keeps its owner and mode
set_line() {
  local file=$1 name=$2 value=$3
  grep -q "^$name=" "$file" || fail "$file has no $name"
  NAME=$name VALUE=$value awk 'index($0, ENVIRON["NAME"] "=") == 1 {print ENVIRON["NAME"] "=" ENVIRON["VALUE"]; next} {print}' "$file" > "$file.new"
  cat "$file.new" > "$file"
  rm "$file.new"
}

set_vpn_key() {
  local key
  IFS= read -r key || fail "The key did not arrive"
  [[ $key =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "That is not a WireGuard key"
  umask 077
  set_line "$STACKS/movies/.env" WIREGUARD_PRIVATE_KEY "$key"
  cd "$STACKS/movies"
  docker compose up -d
}

set_photos_key() {
  local id secret stack service
  read_aws_key
  umask 077
  for stack in photos papra; do
    set_line "$STACKS/$stack/.env" AWS_ACCESS_KEY_ID "$id"
    set_line "$STACKS/$stack/.env" AWS_SECRET_ACCESS_KEY "$secret"
    service=backup
    if [[ $stack == photos ]]; then service=s3-sync; fi
    (cd "$STACKS/$stack" && docker compose up -d "$service")
  done
}

# Prefix diagnostic output with its command. The record separator keeps prompts
# out of the data Handrail checks for errors. Only fixed, read-only calls use this.
diagnostic() {
  printf '\036'
  printf '%q ' "$@"
  printf '\n'
  "$@"
}

request=$REQUEST
case $request in
  update) start_unit homecloud-update.service ;;
  update-state) unit_state homecloud-update.service ;;
  patch) start_unit homecloud-patch.service ;;
  patch-state) unit_state homecloud-patch.service ;;
  "logs update" | "logs patch") diagnostic journalctl -u "homecloud-${request#logs }" -n 80 -o short-iso --no-pager ;;
  vpn-address)
    echo "downloads $(docker exec qbittorrent curl -s -m 15 https://ipinfo.io/ip || true)"
    echo "home $(curl -s -m 15 https://ipinfo.io/ip || true)"
    ;;
  set-vpn-key) set_vpn_key ;;
  set-backup-key) set_backup_key ;;
  set-photos-key) set_photos_key ;;
  *)
    if [[ $request =~ ^restart-container\ ([a-z][a-z0-9_-]*)$ ]]; then
      container "${BASH_REMATCH[1]}"
      docker restart "${BASH_REMATCH[1]}"
    elif [[ $request =~ ^container-state\ ([a-z][a-z0-9_-]*)$ ]]; then
      container "${BASH_REMATCH[1]}"
      docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "${BASH_REMATCH[1]}"
    elif [[ $request =~ ^restore-test(|-state|-logs)\ ([a-z][a-z0-9-]*)$ ]]; then
      what=${BASH_REMATCH[1]}
      unit=$(restore_test_unit "${BASH_REMATCH[2]}")
      case $what in
        -state) unit_state "$unit" ;;
        -logs) diagnostic journalctl -u "$unit" -n 40 -o short-iso --no-pager ;;
        *) start_unit "$unit" ;;
      esac
    elif [[ $request =~ ^container-logs\ ([a-z][a-z0-9_-]*)$ ]]; then
      container "${BASH_REMATCH[1]}"
      diagnostic docker logs --tail 40 "${BASH_REMATCH[1]}" 2>&1
    elif [[ $request =~ ^backup-logs\ ([a-z][a-z0-9-]*)$ ]]; then
      backup_unit "${BASH_REMATCH[1]}" > /dev/null
      diagnostic journalctl -u "homecloud-backup@${BASH_REMATCH[1]}" -n 40 -o short-iso --no-pager
    elif [[ $request =~ ^backup\ ([a-z][a-z0-9-]*)$ ]]; then
      unit=$(backup_unit "${BASH_REMATCH[1]}")
      start_unit "$unit"
    elif [[ $request =~ ^backup-state\ ([a-z][a-z0-9-]*)$ ]]; then
      unit=$(backup_unit "${BASH_REMATCH[1]}")
      unit_state "$unit"
    else
      fail "This key cannot do that"
    fi
    ;;
esac
