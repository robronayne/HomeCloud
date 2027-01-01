#!/bin/bash
# Runs in a container, see run.sh. Tests what the key of Handrail can do on a Pi and on the VM, with a
# real sshd and the real scripts. Only systemctl, journalctl, docker and the like are fakes, which
# write down what they were asked.
set -euo pipefail

FAILED=0
CALLS=/tmp/calls
ANSWERS=/tmp/answers

apt-get update -q > /dev/null
apt-get install -y -q --no-install-recommends openssh-server openssh-client sudo > /dev/null 2>&1

# ------------------------------------------------------------------------------
# FAKES
# ------------------------------------------------------------------------------
mkdir -p "$ANSWERS" /etc/homecloud-backup/jobs /etc/homecloud /run/sshd
touch "$CALLS" /etc/homecloud-backup/jobs/photos /etc/systemd/system/k3s-agent.service
chmod 666 "$CALLS"
echo emby > /etc/homecloud/handrail-containers
for command in systemctl systemd-run journalctl docker k3s vcgencmd; do
  cat > "/usr/local/bin/$command" << 'FAKE'
#!/bin/bash
name=$(basename "$0")
echo "$name $*" >> /tmp/calls
case "$name $1" in
  "systemctl show") cat /tmp/answers/show ;;
  journalctl*) cat /tmp/answers/journal ;;
esac
FAKE
  chmod 755 "/usr/local/bin/$command"
done
# What the machine writes down itself, which Fluent Bit sends to Loki
cat > /usr/local/bin/logger << 'FAKE'
#!/bin/bash
echo "${@: -1}" >> /tmp/log
FAKE
chmod 755 /usr/local/bin/logger
apt-get install -y -q --no-install-recommends jq > /dev/null 2>&1
state() { printf 'ActiveState=%s\nResult=%s\nJob=%s\n' "$1" "$2" "${3:-}" > "$ANSWERS/show"; }
state inactive success
echo "all is fine" > "$ANSWERS/journal"

# ------------------------------------------------------------------------------
# WHAT THE ANSIBLE ROLES DO, with the lines that are in them
# ------------------------------------------------------------------------------
useradd --system --shell /bin/sh --create-home --password '*' handrail
sed -n 's/^ *\(handrail ALL=.*\)$/\1/p' /repo/cluster/ansible/roles/handrail/tasks/main.yaml > /etc/sudoers.d/homecloud-handrail
visudo -cqf /etc/sudoers.d/homecloud-handrail
ssh-keygen -q -t ed25519 -N '' -f /tmp/key
ssh-keygen -q -A

# Installs one of the two machines. The second argument replaces the addresses it accepts
machine() {
  local role=/repo/$1/ansible/roles/handrail options
  install -m 755 "$role/files/homecloud-handrail.sh" /usr/local/sbin/homecloud-handrail
  options=$(sed -n "s/^ *key_options: '\(.*\)'$/\1/p" "$role/tasks/main.yaml")
  [[ $options == restrict,from=*command=* ]] || { echo "FAILED  no key_options in $role"; exit 1; }
  if [[ -n ${2:-} ]]; then options="restrict,from=\"$2\",command=${options#*,command=}"; fi
  install -d -o handrail -m 700 ~handrail/.ssh
  echo "$options $(cat /tmp/key.pub)" > ~handrail/.ssh/authorized_keys
}
/usr/sbin/sshd -o Port=22 -o Port=2222 -o PasswordAuthentication=no

ask() {
  ssh -i /tmp/key -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    -o BatchMode=yes "${OPTIONS[@]}" handrail@127.0.0.1 "$@" 2>&1 < /dev/null
}
OPTIONS=(-T)

# says <what> <text in the answer> <request>
says() {
  local output
  : > "$CALLS"
  output=$(ask "$3" || true)
  if [[ $output == *"$2"* ]]; then echo "ok      $1"; else echo "FAILED  $1: $output"; FAILED=1; fi
}
called() {
  if grep -qxF -- "$1" "$CALLS"; then echo "ok      ... $1"; else echo "FAILED  did not run: $1"; cat "$CALLS"; FAILED=1; fi
}
called_nothing() {
  if [[ ! -s $CALLS ]]; then echo "ok      ... and ran nothing"; else echo "FAILED  it ran:"; cat "$CALLS"; FAILED=1; fi
}
# logs <what> <jq expression about the last line>
logs() {
  if tail -n 1 /tmp/log | jq -e "$2" > /dev/null; then echo "ok      logged: $1"; else echo "FAILED  logged: $1: $(tail -n 1 /tmp/log)"; FAILED=1; fi
}
no() { says "no: $1" "${3:-ERROR This key cannot do that}" "$2"; called_nothing; }

# ------------------------------------------------------------------------------
# A PI
# ------------------------------------------------------------------------------
machine cluster
says "not from elsewhere" "Permission denied" health
called_nothing

machine cluster 127.0.0.1
says "restart" "restarting" restart
called "systemd-run --quiet --collect --on-active=3 systemctl reboot"
says "restart Kubernetes" "restarted k3s-agent" restart-kubernetes
called "systemctl restart k3s-agent"
logs "what worked" '.level == "info" and .request == "restart-kubernetes" and .exit == 0'
says "health" "systemctl list-units --failed --plain --no-legend" health
says "journal prompt" $'\036journalctl -u k3s-agent' "logs kubernetes"
says "second disk prompt" $'\036journalctl -k' disk-log
says "the metrics service" "does not answer" exporter-state
called "systemctl is-active node_exporter"
says "restart only that" "restarted node_exporter" restart-exporter
called "systemctl restart node_exporter"
logs "no line for what only reads" '.request == "restart-exporter"'
says "which start this is" "$(cat /proc/sys/kernel/random/boot_id)" boot-id
says "check a disk" "started" "disk-check write"
called "systemctl start --no-block homecloud-disk-check@write.service"
says "it is done" "ok" "disk-check-state write"
echo "ERROR it came back different" > "$ANSWERS/journal"
says "it found something" "found" "disk-check-state write"
state failed exit-code
says "it broke" "failed" "disk-check-state write"
state inactive success 123
says "it waits for its turn" "running" "disk-check-state write"
says "not twice at once" "ERROR It is running already" "disk-check write"
state inactive success
says "a backup" "started" "backup photos"
called "systemctl start --no-block homecloud-backup@photos.service"
says "how it went" "ok" "backup-state photos"
no "a backup that is not there" "backup other" "ERROR This machine has no backup named other"

logs "why it was refused" '.level == "err" and .exit == 3 and .request == "backup other" and (.message | contains("no backup named other"))'
# shellcheck disable=SC2016
sed -i 's/^case "$name $1" in/if [[ "$name $1" == "systemctl restart" ]]; then echo "Job failed"; exit 5; fi\n&/' /usr/local/bin/systemctl
says "a command that fails" "Job failed" restart-exporter
logs "which line failed" '.exit == 5 and (.message | contains("systemctl restart node_exporter"))'

no "a shell" ""
no "another command" "id"
no "a second command" "restart; id"
no "a second line" $'restart\nid'
no "a command in a command" "backup \$(id)"
no "a quote" "backup \"x\\"
logs "a quote" '.level == "err"'
no "a file somewhere else" "backup ../../passwd"
no "another check" "disk-check format"
OPTIONS=(-tt)
says "no: a terminal" "PTY allocation request failed" bash
called_nothing
OPTIONS=(-o ExitOnForwardFailure=yes -R 9999:127.0.0.1:22)
says "no: a tunnel" "remote port forwarding failed" health
OPTIONS=(-T)
if sudo -u handrail sudo -n id > /dev/null 2>&1; then echo "FAILED  sudo runs anything"; FAILED=1; else echo "ok      no: sudo for anything else"; fi

# ------------------------------------------------------------------------------
# THE VM
# ------------------------------------------------------------------------------
machine vm
says "not from elsewhere" "Permission denied" update
called_nothing

machine vm 127.0.0.1
says "restart a container" "" "restart-container emby"
called "docker restart emby"
says "deploy" "started" update
called "systemctl start --no-block homecloud-update.service"
says "patch" "started" patch
called "systemctl start --no-block homecloud-patch.service"
says "how it went" "ok" patch-state
no "a container that is not in the list" "restart-container gluetun" "ERROR gluetun cannot be restarted from here"
no "a pattern" "restart-container em.y"
no "an option of docker" "restart-container --time=0"
no "restart the VM" restart
no "a shell" "bash"
exit $FAILED
