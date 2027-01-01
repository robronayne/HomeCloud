#!/bin/bash
# What the buttons of Handrail can do on this Pi, and nothing else. Installed by the handrail
# Ansible role. The key of Handrail starts only this, with what was asked for as one piece of text:
#
#   boot-id                        which start of the Pi this is
#   restart                        restarts the Pi
#   restart-kubernetes             restarts k3s. What runs on it keeps running
#   health                         power, temperature, memory and disks
#   exporter-state                 whether the service that measures this Pi runs and answers
#   restart-exporter               restarts that service, and nothing else
#   certificates                   when the certificates of k3s end
#   disk-check write|files|read    starts one of the checks of the disk
#   disk-check-state <the same>    prints "running", "ok", "found" or "failed"
#   damaged-files                  what the last check of the files found
#   disk-log                       what the checks and Linux said about the disks
#   repair-packages                installs the packages of damaged system files again
#   clean-images                   removes the container images that nothing uses
#   logs kubernetes|patch|disk|last-start    the newest lines of one of these
#   neighbor <address>             whether another Pi can be reached from this one
#   undo-k3s                       goes back to the k3s from before the last patching. Not on the master
#   power-off                      turns the Pi off, so that its card or drive can come out
#   unmount-ssd, mount-ssd, ssd-state    lets go of the SSD so that it can be unplugged, and takes it back
#   rescue-send                    prints the data of the services on this Pi, as a tar file
#   rescue-receive <pi>            keeps such a file on the SSD of the master
#   rescue-list, rescue-delete     what is kept there
#   backup <job>                   starts a backup of this machine
#   backup-state <job>             prints "running", "ok" or "failed"
#   backup-logs <job>              the newest lines of that backup
#   set-backup-key                 reads a new AWS key for the backups, as two lines
set -Eeuo pipefail

JOBS=/etc/homecloud-backup/jobs
AWS_KEY=/etc/homecloud-backup/aws
SSD=/mnt/ssd
K3S_DATA=/var/lib/rancher/k3s
RESCUE=$SSD/rescue
# When each check was started from here, to find what it said
STARTED=/run/homecloud-handrail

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
      boot-id | health | certificates | damaged-files | disk-log | rescue-list | neighbor\ * | logs\ * | *-state* | *-logs\ *) ;;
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

k3s_service() {
  local service
  for service in k3s k3s-agent; do
    if [[ -f /etc/systemd/system/$service.service ]]; then echo "$service"; return; fi
  done
  fail "This Pi runs no Kubernetes"
}

backup_unit() {
  if [[ ! -f $JOBS/$1 ]]; then fail "This machine has no backup named $1"; fi
  echo "homecloud-backup@$1.service"
}

disk_check() {
  mkdir -p "$STARTED"
  # Before it starts, or its first lines could be missed
  date +%s > "$STARTED/$1.new"
  start_unit "homecloud-disk-check@$1.service"
  mv "$STARTED/$1.new" "$STARTED/$1"
}

# The check itself also ends well when it finds something. The alerts come from its metrics
disk_check_state() {
  local state since errors
  state=$(unit_state "homecloud-disk-check@$1.service")
  if [[ $state == ok ]]; then
    since=$(cat "$STARTED/$1" 2> /dev/null) || fail "It was not started from here"
    errors=$(journalctl -u "homecloud-disk-check@$1" --since "@$since" -o cat | grep -c ERROR || true)
    if [[ $errors != 0 ]]; then state=found; fi
  fi
  echo "$state"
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

# ------------------------------------------------------------------------------
# The SSD
# ------------------------------------------------------------------------------
only_master() { [[ -f /etc/systemd/system/k3s.service ]] || fail "Only the master has the SSD"; }

ssd_state() {
  only_master
  if ! mountpoint -q "$SSD"; then echo unmounted; elif mountpoint -q "$K3S_DATA"; then echo mounted; else echo partly; fi
}

# The containers go on without k3s, and their files are on the SSD, so they have to end first. Not with
# k3s-killall.sh, which deletes the folder that the SSD is mounted on
unmount_ssd() {
  local group mount
  only_master
  mountpoint -q "$SSD" || fail "The SSD is not mounted"
  echo "Stopping Kubernetes"
  systemctl stop k3s
  echo "Stopping its containers"
  for group in /sys/fs/cgroup/kubepods /sys/fs/cgroup/kubepods.slice; do
    if [[ -w $group/cgroup.kill ]]; then echo 1 > "$group/cgroup.kill"; fi
  done
  pkill -KILL -f "^$K3S_DATA/data/[^ ]*/containerd-shim" || true
  sleep 2
  awk '$2 ~ "^(/run/k3s|/var/lib/kubelet)/" {print $2}' /proc/mounts | sort -r | while read -r mount; do
    umount "$mount" 2> /dev/null || umount -l "$mount" || true
  done
  sync
  echo "Letting go of the drive"
  for _ in 1 2 3 4 5 6; do
    if mountpoint -q "$K3S_DATA"; then umount "$K3S_DATA" 2> /dev/null || true; fi
    if ! mountpoint -q "$K3S_DATA" && umount "$SSD" 2> /dev/null; then
      echo "It can be unplugged now"
      return
    fi
    sleep 2
  done
  fuser -vm "$SSD" 2>&1 | tail -n 10 || true
  mountpoint -q "$K3S_DATA" || mount "$K3S_DATA"
  systemctl start --no-block k3s
  fail "Something still uses it, so Kubernetes was started again. DO NOT UNPLUG IT. Turn the Pi off instead"
}

mount_ssd() {
  only_master
  mountpoint -q "$SSD" || mount "$SSD" || fail "It cannot be mounted. Check the cable, and then restart the master"
  mountpoint -q "$K3S_DATA" || mount "$K3S_DATA" || fail "The data of Kubernetes is not on it"
  [[ -e $K3S_DATA/.homecloud-ssd ]] || fail "This is not the SSD of the cluster"
  systemctl start --no-block k3s
  echo "It is back, and Kubernetes is starting"
}

# ------------------------------------------------------------------------------
# Repairs
# ------------------------------------------------------------------------------
damaged() { journalctl -u homecloud-disk-check@files --since -8d -o cat | sed -n "s/.*Damaged ($1): //p" | awk '{print $1}' | grep '^/' | sort -u || true; }

repair_packages() {
  local file package packages=()
  while read -r file; do
    package=$(dpkg -S "$file" 2> /dev/null | head -n 1 | cut -d: -f1) || true
    if [[ $package =~ ^[a-z0-9][a-z0-9+.-]+$ ]]; then packages+=("$package"); else echo "No package has $file"; fi
  done < <(damaged system)
  if ((${#packages[@]} == 0)); then echo "No damaged file belongs to a package"; return; fi
  mapfile -t packages < <(printf '%s\n' "${packages[@]}" | sort -u)
  echo "Installing again: ${packages[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --reinstall "${packages[@]}"
}

undo_k3s() {
  local before=/var/lib/homecloud/patch/k3s-before
  [[ -f /etc/systemd/system/k3s-agent.service ]] || fail "Only on a worker. The database of the master has changed since"
  [[ -f $before ]] || fail "There is no older version here"
  cp "$before" /usr/local/bin/k3s.new && mv /usr/local/bin/k3s.new /usr/local/bin/k3s
  systemctl restart k3s-agent
  k3s --version | head -n 1
}

logs() {
  case $1 in
    kubernetes) diagnostic journalctl -u "$(k3s_service)" -n 60 -o short-iso --no-pager ;;
    patch) diagnostic journalctl -u homecloud-patch-run -n 80 -o short-iso --no-pager ;;
    disk) diagnostic journalctl -u 'homecloud-disk-check@*' -n 50 -o short-iso --no-pager ;;
    # The end of the start before this one: what the Pi said right before it stopped
    last-start) diagnostic journalctl -b -1 -p warning -n 40 -o short-iso --no-pager 2>&1 || true ;;
  esac
}

neighbor() {
  if ping -c 3 -W 2 "$1" > /dev/null 2>&1; then echo "ping yes"; else echo "ping no"; fi
  # Its network card answers this even when Linux on it does not
  echo "network $(ip neigh show "$1" | awk '{print $NF}' | head -n 1)"
}

health() {
  diagnostic uptime
  diagnostic vcgencmd get_throttled || true
  diagnostic vcgencmd measure_temp || true
  diagnostic free -h
  diagnostic df -h -x tmpfs -x devtmpfs -x overlay -x efivarfs
  diagnostic systemctl list-units --failed --plain --no-legend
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
  boot-id) cat /proc/sys/kernel/random/boot_id ;;
  # In a moment, so that this answer still gets out
  restart)
    systemd-run --quiet --collect --on-active=3 systemctl reboot
    echo restarting
    ;;
  restart-kubernetes)
    service=$(k3s_service)
    systemctl restart "$service"
    echo "restarted $service"
    ;;
  health) health ;;
  certificates)
    k3s_service > /dev/null
    k3s certificate check --output table 2>&1 | grep -v CertSign
    ;;
  "disk-check write" | "disk-check files" | "disk-check read") disk_check "${request#disk-check }" ;;
  "disk-check-state write" | "disk-check-state files" | "disk-check-state read") disk_check_state "${request#disk-check-state }" ;;
  repair-packages) repair_packages ;;
  exporter-state)
    state=$(systemctl is-active node_exporter || true)
    if timeout 5 bash -c '</dev/tcp/127.0.0.1/9100' 2> /dev/null; then echo "$state, answers"; else echo "$state, does not answer"; fi
    ;;
  restart-exporter)
    systemctl restart node_exporter
    echo "restarted node_exporter"
    ;;
  clean-images)
    k3s_service > /dev/null
    k3s crictl rmi --prune
    ;;
  "logs kubernetes" | "logs patch" | "logs disk" | "logs last-start") logs "${request#logs }" ;;
  undo-k3s) undo_k3s ;;
  power-off)
    systemd-run --quiet --collect --on-active=3 systemctl poweroff
    echo "turning off"
    ;;
  ssd-state) ssd_state ;;
  unmount-ssd) unmount_ssd ;;
  mount-ssd) mount_ssd ;;
  rescue-send)
    [[ -d $K3S_DATA/storage && ! -f /etc/systemd/system/k3s.service ]] || fail "No service keeps data on this Pi"
    # A file that cannot be read any more must not stop the rest
    tar -C "$K3S_DATA/storage" --ignore-failed-read -cf - .
    ;;
  rescue-list)
    only_master
    ls -lh "$RESCUE" 2> /dev/null || echo "Nothing is kept there"
    ;;
  rescue-delete)
    only_master
    rm -rf -- "$RESCUE"
    echo deleted
    ;;
  set-backup-key) set_backup_key ;;
  damaged-files)
    printf '\036%s\n' "journalctl -u homecloud-disk-check@files --since -8d -o cat | grep Damaged | sort -u | tail -n 100"
    journalctl -u homecloud-disk-check@files --since -8d -o cat | grep Damaged | sort -u | tail -n 100 || true
    ;;
  disk-log)
    printf '\036%s\n' "journalctl -u 'homecloud-disk-check@*' -p info --since -40d -o short-iso | grep -E 'ERROR|WARN' | tail -n 50"
    journalctl -u 'homecloud-disk-check@*' -p info --since -40d -o short-iso | grep -E 'ERROR|WARN' | tail -n 50 || true
    printf '\036%s\n' "journalctl -k --since -7d -o short-iso | grep -iE 'mmc|sd[a-z]|ext4|I/O error|usb.*disconnect' | tail -n 50"
    journalctl -k --since -7d -o short-iso | grep -iE 'mmc|sd[a-z]|ext4|I/O error|usb.*disconnect' | tail -n 50 || true
    ;;
  *)
    if [[ $request =~ ^backup\ ([a-z][a-z0-9-]*)$ ]]; then
      unit=$(backup_unit "${BASH_REMATCH[1]}")
      start_unit "$unit"
    elif [[ $request =~ ^backup-logs\ ([a-z][a-z0-9-]*)$ ]]; then
      backup_unit "${BASH_REMATCH[1]}" > /dev/null
      diagnostic journalctl -u "homecloud-backup@${BASH_REMATCH[1]}" -n 40 -o short-iso --no-pager
    elif [[ $request =~ ^neighbor\ (10\.77\.0\.[0-9]{1,3})$ ]]; then
      neighbor "${BASH_REMATCH[1]}"
    elif [[ $request =~ ^rescue-receive\ ([a-z][a-z0-9-]*)$ ]]; then
      only_master
      mountpoint -q "$SSD" || fail "The SSD is not mounted"
      mkdir -p "$RESCUE"
      chmod 700 "$RESCUE"
      (umask 077 && cat > "$RESCUE/${BASH_REMATCH[1]}.tar.new")
      tar -tf "$RESCUE/${BASH_REMATCH[1]}.tar.new" > /dev/null || fail "The copy is not complete"
      mv "$RESCUE/${BASH_REMATCH[1]}.tar.new" "$RESCUE/${BASH_REMATCH[1]}.tar"
      echo "Kept $(du -h "$RESCUE/${BASH_REMATCH[1]}.tar" | cut -f1) in $RESCUE"
    elif [[ $request =~ ^backup-state\ ([a-z][a-z0-9-]*)$ ]]; then
      unit=$(backup_unit "${BASH_REMATCH[1]}")
      unit_state "$unit"
    else
      fail "This key cannot do that"
    fi
    ;;
esac
