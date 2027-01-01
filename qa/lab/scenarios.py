"""Everything the test page can break. Each scenario is one entry of SCENARIOS, and lab.py runs it.

  alert     the alert it has to cause, with the labels that tell it from others
  made_up   True if nothing really breaks, and only a measurement is written that this simulation cannot take
  start, fix, undo    lists of (where, command). "fix" is what a person would do by hand outside Handrail, and "undo"
            puts everything back, no matter what was done before. So each command in "undo" has to work twice
  line      a graph: its name, its unit, and the question to Prometheus
  facts     what to look at on the machines while it runs: a name, where, and the command

"where" is a machine, "control" for kubectl, "internet" for bin/qa internet, "laptop", or "plug:postgres" for its plug."""
import json

SAVED = "/var/lib/homecloud/qa-lab"
METRICS = "/var/lib/homecloud/metrics"
VPN_STATUS = "kubectl patch vpnegress vpn -n apps --subresource=status --type=merge -p "
CREDENTIAL = "kubectl patch expiringcredential protonvpn -n vpn "
DB_WAIT = "for i in $(seq 40); do systemctl is-active -q postgresql@17-main && exit 0; sleep 1; done; exit 1"
KUMA = "$(ls -d /var/lib/rancher/k3s/storage/*_monitoring_uptime-kuma)"
# The agent measures every 5 minutes, and once when it starts
MEASURE = ("control", "kubectl get pods -n homecloud --field-selector spec.nodeName=worker1 -o name | grep agent | xargs kubectl delete -n homecloud --wait=false")

LEAK = json.dumps({"apiVersion": "v1", "kind": "List", "items": [
    # Policies add up, so this one undoes the lockdown: its pods really reach the internet with the address of the house
    {"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy", "metadata": {"name": "qa-leak", "namespace": "apps"},
     "spec": {"podSelector": {}, "policyTypes": ["Egress"], "egress": [{}]}},
    {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "qa-leak", "namespace": "apps"},
     "spec": {"replicas": 2, "selector": {"matchLabels": {"app": "qa-leak"}}, "template": {"metadata": {"labels": {"app": "qa-leak"}}, "spec": {
         "terminationGracePeriodSeconds": 5, "automountServiceAccountToken": False, "containers": [{
             "name": "idle", "image": "docker.io/rancher/mirrored-library-busybox:1.38.0", "command": ["sleep", "infinity"], "resources": {"limits": {"memory": "16Mi"}},
             "securityContext": {"allowPrivilegeEscalation": False, "runAsNonRoot": True, "runAsUser": 65534, "capabilities": {"drop": ["ALL"]}}}]}}}}]})
CERTIFICATE = json.dumps({"apiVersion": "cert-manager.io/v1", "kind": "Certificate", "metadata": {"name": "qa-lab", "namespace": "monitoring"},
                          "spec": {"secretName": "qa-lab-certificate", "duration": "480h", "renewBefore": "1h", "dnsNames": ["qa-lab.homecloud.internal"],
                                   "issuerRef": {"name": "homecloud-ca", "kind": "ClusterIssuer"}}})
UNKNOWN = json.dumps({"apiVersion": "homecloud.internal/v1alpha1", "kind": "ExpiringCredential", "metadata": {"name": "qa-lab", "namespace": "vpn"},
                      "spec": {"displayName": "Key with a wrong name", "vaultItem": "qa-lab-does-not-exist", "lifetime": "365d"}})
KYVERNO = json.dumps({"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "kyverno-admission-controller", "namespace": "kyverno", "labels": {"qa-lab": "yes"}},
                      "spec": {"replicas": 1, "selector": {"matchLabels": {"app": "qa-lab"}}, "template": {"metadata": {"labels": {"app": "qa-lab"}}, "spec": {
                          "containers": [{"name": "kyverno", "image": "127.0.0.1:9/qa-lab/does-not-exist:1", "resources": {"limits": {"memory": "16Mi"}}}]}}}})
# Keeps the space in a file without a name, which cannot overwrite anything and is gone when this ends
FILL = """
import os, subprocess, tempfile, time
path = "/mnt/media"
if "/drives/sda ext4" not in subprocess.check_output(["findmnt", "-rno", "SOURCE,FSTYPE", "--mountpoint", path], text=True):
    raise SystemExit("The media disk of the simulation is not mounted")
with tempfile.TemporaryFile(dir=path) as file:
    disk = os.fstatvfs(file.fileno())
    size, free = disk.f_blocks * disk.f_frsize, disk.f_bavail * disk.f_frsize
    if not 1.5 * 2**30 < size < 2.5 * 2**30 or free < size * .2:
        raise SystemExit("That is not the healthy 2 GB disk of the simulation")
    os.posix_fallocate(file.fileno(), 0, int(free - .11 * size))
    time.sleep(7200)
"""


def apply(text):
    return "control", f"kubectl apply --server-side --force-conflicts --validate=false -f - <<'END'\n{text}\nEND"


def reading(machine, name, *lines):
    """A measurement that nothing here can take, in a file of its own that Node Exporter reads."""
    return [(machine, f"printf '%s\\n' {' '.join(chr(39) + line + chr(39) for line in lines)} > {METRICS}/qa-lab-{name}.prom && chmod 644 {METRICS}/qa-lab-{name}.prom")]


def no_reading(machine, name):
    return [(machine, f"rm -f {METRICS}/qa-lab-{name}.prom")]


def older(machine, file, metric, age):
    """Sets the date in a real measurement back, as if that much time had passed."""
    return machine, f"sed -i -E \"s/^({metric}(\\{{.*\\}})?) .*/\\1 $(date -d '{age} ago' +%s)/\" {file} && grep '^{metric}' {file}"


def save(machine, file):
    return machine, f"mkdir -p {SAVED} && if [ -f {file} ]; then cp -p {file} {SAVED}/; else rm -f {SAVED}/$(basename {file}); fi"


def put_back(machine, file):
    return machine, f"if [ -f {SAVED}/$(basename {file}) ]; then mv {SAVED}/$(basename {file}) {file}; else rm -f {file}; fi"


PSLOG = "/usr/bin/pslog"
DUMP = "/srv/homecloud/photos/db-backup/immich-db.sql"
PATCH = f"{METRICS}/patch.prom"
SCENARIOS = [
    # ------------------------------------------------------------------------------ Pis and Kubernetes
    *[dict(id="exporter" if node == "postgres" else f"exporter-{node}", group="Pis and Kubernetes", title=f"node_exporter on {node} stops", alert=("PiDown", {"node": node}),
           what=f"The metrics service of {node} is stopped. Everything else on it goes on, but to Prometheus the Pi looks dead.",
           expect=f"Handrail should find that {node} still answers over SSH, and offer to restart node_exporter. It should not offer to reboot the Pi.",
           start=[(node, "systemctl stop node_exporter")], undo=[(node, "systemctl start node_exporter")],
           line=(f"Scrape of {node} works", "", f'up{{instance="{node}:9100"}}'), facts=[("node_exporter", node, "systemctl is-active node_exporter")])
      for node in ("postgres", "master", "worker1")],
    dict(id="power", group="Pis and Kubernetes", title="postgres loses its power", alert=("PiDown", {"node": "postgres"}),
         what="The plug of postgres is pulled out. Nothing is shut down cleanly.",
         expect="No button can help. Handrail should say that nothing hears the Pi, and send you to its plug. There should be one alert: the one about its lost database stays away while the Pi is down.",
         start=[("plug:postgres", "off")], fix=("Put the plug back in", [("plug:postgres", "on")]), undo=[("plug:postgres", "on")],
         line=("postgres answers", "", 'up{instance="postgres:9100"}'), facts=[("Plug", "plug:postgres", "state")]),
    dict(id="power-master", group="Pis and Kubernetes", title="master loses its power", alert=("PiDown", {"node": "master"}),
         what="The plug of master is pulled out. This page watches the cluster through the Kubernetes API on it, so it sees no alert and no changes until the plug is back. Pods on worker1 go on, so watch Handrail instead: the alert is there after about 2 minutes.",
         expect="Handrail runs on worker1 and should still open. It should say that master is down and send you to its plug. Checks that ask Kubernetes cannot answer. Put the plug back when you are done: the API needs a minute or two to come back.",
         start=[("plug:master", "off")], fix=("Put the plug back in", [("plug:master", "on")]), undo=[("plug:master", "on")],
         line=("Scrape of master works", "", 'up{instance="master:9100"}'), facts=[("Plug", "plug:master", "state")]),
    dict(id="power-worker2", group="Pis and Kubernetes", title="worker2 loses its power", alert=("PiDown", {"node": "worker2"}), needs="worker2",
         what="The plug of worker2 is pulled out. With worker1 this cannot be shown, because Prometheus, Alertmanager and Handrail run there.",
         expect="Handrail should say that worker2 is down and send you to its plug.",
         start=[("plug:worker2", "off")], fix=("Put the plug back in", [("plug:worker2", "on")]), undo=[("plug:worker2", "on")],
         line=("Scrape of worker2 works", "", 'up{instance="worker2:9100"}'), facts=[("Plug", "plug:worker2", "state")]),
    dict(id="paused", group="Pis and Kubernetes", title="worker1 is cordoned", alert=("PiOutOfService", {"node": "worker1"}),
         what="kubectl cordon worker1, as if somebody forgot to end a repair.",
         expect="Handrail should find worker1 Ready, and offer to uncordon it.",
         start=[("control", "kubectl cordon worker1")], undo=[("control", "kubectl uncordon worker1")],
         line=("worker1 is cordoned", "", 'kube_node_spec_unschedulable{node="worker1"}'), facts=[]),
    dict(id="kubernetes", group="Pis and Kubernetes", title="Kubernetes stops on worker2", alert=("KubernetesDown", {"node": "worker2"}), needs="worker2",
         what="The service k3s-agent on worker2 is stopped. The Pi itself goes on.",
         expect="Handrail should see that the Pi is fine, and offer to restart Kubernetes.",
         start=[("worker2", "systemctl stop k3s-agent")], undo=[("worker2", "systemctl start k3s-agent")],
         line=("worker2 is ready", "", 'kube_node_status_condition{node="worker2",condition="Ready",status="true"}'), facts=[("k3s-agent", "worker2", "systemctl is-active k3s-agent")]),
    dict(id="hot", group="Pis and Kubernetes", title="worker1 gets too hot", alert=("PiHot", {"node": "worker1"}), made_up=True,
         what="A container has no thermometer, so worker1 reports 82 °C and postgres 48 °C.",
         expect="Handrail should see that the others are cool. What it says then depends on how busy worker1 is at the moment.",
         start=reading("worker1", "hot", 'node_thermal_zone_temp{type="cpu-thermal",zone="0"} 82') + reading("postgres", "hot", 'node_thermal_zone_temp{type="cpu-thermal",zone="0"} 48'),
         fix=("Let it cool down to 55 °C", reading("worker1", "hot", 'node_thermal_zone_temp{type="cpu-thermal",zone="0"} 55')),
         undo=no_reading("worker1", "hot") + no_reading("postgres", "hot"), line=("Temperature of worker1", " °C", 'node_thermal_zone_temp{instance="worker1:9100"}'), facts=[]),

    # ------------------------------------------------------------------------------ Disks and storage
    dict(id="unmounted", group="Disks and storage", title="The drive of postgres is not mounted", alert=("DiskMissing", {"node": "postgres"}),
         what="PostgreSQL is stopped and its drive unmounted, as after a start with a loose cable. The disk test runs at once instead of within 15 minutes.",
         expect="Handrail should offer to restart the Pi, which mounts the drive and starts the database again.",
         start=[("postgres", "systemctl stop postgresql@17-main postgresql && umount /mnt/postgres_data && systemctl start homecloud-disk-check@write")],
         undo=[("postgres", "mountpoint -q /mnt/postgres_data || mount /mnt/postgres_data; systemctl start postgresql postgresql@17-main; systemctl start homecloud-disk-check@write")],
         line=("Drive mounted", "", 'homecloud_disk_mounted{instance="postgres:9100"}'), facts=[("Drive", "postgres", "mountpoint -q /mnt/postgres_data && echo mounted || echo not mounted"), ("PostgreSQL", "postgres", "systemctl is-active postgresql@17-main")]),
    dict(id="drive", group="Disks and storage", title="The drive of postgres stops answering", alert=("DiskErrorLogged", {"node": "postgres"}),
         what="The drive answers everything with errors, as when its cable comes loose. Linux logs errors, and PostgreSQL stops.",
         expect="Handrail should find the errors in the log, and point to the disk. The same alert names the other machines too, because in this simulation they share one kernel. HandrailNoDatabase follows. Once the drive is back, Handrail should call it near its end of life and let you close the alert. The errors stay in the log for 7 days, so Handrail may blame the disk in other scenarios of postgres too.",
         start=[("plug:postgres", "disk out"), ("postgres", "date > /mnt/postgres_data/qa-lab.txt; sync /mnt/postgres_data/qa-lab.txt; sync -f /mnt/postgres_data; true")],
         undo=[("plug:postgres", "disk in"), ("plug:postgres", "off"), ("plug:postgres", "check-drive"), ("plug:postgres", "on"), ("postgres", DB_WAIT),
               ("postgres", "rm -f /mnt/postgres_data/qa-lab.txt; systemctl start homecloud-disk-check@write")],
         line=("Handrail reaches its database", "", "handrail_database_up"),
         facts=[("Drive", "postgres", "findmnt -rno OPTIONS /mnt/postgres_data | cut -d, -f1"), ("PostgreSQL", "postgres", "pg_isready -q && echo answers || echo does not answer")]),
    dict(id="files", group="Disks and storage", title="A system file of postgres is damaged", alert=("FilesDamaged", {"node": "postgres", "kind": "system"}),
         what=f"A few bytes of {PSLOG}, a small program that nothing uses, are changed. Then the weekly scan for damaged files runs.",
         expect="Handrail should name the file, and offer to repair it. That really installs its package again. The next suggestion is to check the files once more. \
If a drive of this simulation failed in the last 7 days, Handrail blames the disk instead, because its errors are still in the log. Clear the log here to get the repair button: that deletes the whole log of the simulated postgres.",
         start=[save("postgres", PSLOG), ("postgres", f"echo '# damaged by the test page' >> {PSLOG}"), ("postgres", "systemctl start homecloud-disk-check@files")],
         fix=("Clear the old log and scan again", [("postgres", "journalctl --quiet --rotate --vacuum-time=1s; systemctl start homecloud-disk-check@files")]),
         undo=[("postgres", f"if [ -f {SAVED}/pslog ]; then mv {SAVED}/pslog {PSLOG}; fi"), ("postgres", "systemctl start homecloud-disk-check@files")],
         line=("Damaged files", "", 'sum(homecloud_disk_damaged_files{instance="postgres:9100"})'), facts=[("The file", "postgres", f"grep -q 'test page' {PSLOG} && echo damaged || echo fine")]),
    dict(id="unchecked", group="Disks and storage", title="The disk test of worker1 stopped running", alert=("DiskNotChecked", {"node": "worker1", "check": "write"}),
         what="The timer of the disk test on worker1 is stopped, and the date of the last test set back by an hour, to save the waiting.",
         expect="Handrail should offer to run the disk test. It really runs, and ends the alert. The timer stays off until you put everything back.",
         start=[("worker1", "systemctl stop homecloud-disk-check@write.timer"), older("worker1", "/run/homecloud-metrics/disk-write.prom", "homecloud_disk_write_test_last_run_timestamp_seconds", "60 minutes")],
         undo=[("worker1", "systemctl start homecloud-disk-check@write.timer; systemctl start homecloud-disk-check@write")],
         line=("Minutes since the last test", " min", '(time() - homecloud_disk_write_test_last_run_timestamp_seconds{instance="worker1:9100"}) / 60'), facts=[("Timer", "worker1", "systemctl is-active homecloud-disk-check@write.timer")]),
    dict(id="unhealthy", group="Disks and storage", title="The SSD says that it will fail", alert=("DiskUnhealthy", {"node": "master"}), made_up=True,
         what="The SSD here is a file, which cannot say how healthy it is. So the master reports an SSD that expects to fail.",
         expect="Handrail should tell you not to restart the master, and how to replace the drive.",
         start=reading("master", "unhealthy", 'homecloud_disk_smart_healthy{disk="sda"} 0'), undo=no_reading("master", "unhealthy"),
         line=("The SSD calls itself healthy", "", 'homecloud_disk_smart_healthy{instance="master:9100"}'), facts=[]),
    dict(id="media", group="Disks and storage", title="The media disk fills up", alert=("DiskAlmostFull", {"mountpoint": "/mnt/media"}),
         what="Space on the 2 GB media disk of the VM is taken until it is 89% full. No file is touched.",
         expect="There is no button for this disk, because only you know what can go. Handrail should show how full it is.",
         start=[("vm", "systemctl reset-failed qa-lab-media 2> /dev/null; systemd-run --quiet --collect --unit=qa-lab-media /usr/bin/python3 -c '" + FILL + "' && sleep 2 && systemctl is-active qa-lab-media && df -h /mnt/media")],
         fix=("Delete something large", [("vm", "systemctl stop qa-lab-media")]), undo=[("vm", "systemctl stop qa-lab-media 2> /dev/null; true")],
         line=("Media disk in use", " %", '100 * (1 - max(node_filesystem_avail_bytes{instance="vm:9100",mountpoint="/mnt/media"} / node_filesystem_size_bytes{instance="vm:9100",mountpoint="/mnt/media"}))'),
         facts=[("Media disk", "vm", "df --output=pcent /mnt/media | tail -1")]),
    dict(id="volume", group="Disks and storage", title="Uptime Kuma uses too much space", alert=("VolumeOverLimit", {"claim": "uptime-kuma"}),
         what="A file of 560 MB appears in the volume of Uptime Kuma. That is over its first limit, and below the second.",
         expect="Handrail should offer to restart Uptime Kuma. That works, but the file stays, so the alert does too until you delete it.",
         start=[("worker1", f"fallocate -l 560M {KUMA}/qa-lab.bin"), MEASURE], fix=("Delete the large file", [("worker1", f"rm -f {KUMA}/qa-lab.bin"), MEASURE]), undo=[("worker1", f"rm -f {KUMA}/qa-lab.bin"), MEASURE],
         line=("Size of its volume", " MB", 'homecloud_volume_used_bytes{claim="uptime-kuma"} / 1048576'), facts=[("Volume", "worker1", f"du -sm {KUMA} | cut -f1 | sed 's/$/ MB/'")]),
    dict(id="stopped", group="Disks and storage", title="Uptime Kuma is stopped to protect the card", alert=("VolumeStopped", {"claim": "uptime-kuma"}),
         what="The same with a file of 1.1 GB. That is over the second limit, so the operator stops Uptime Kuma.",
         expect="No button. Handrail should say that it was stopped on purpose, and starts by itself once there is space.",
         start=[("worker1", f"fallocate -l 1100M {KUMA}/qa-lab.bin"), MEASURE], fix=("Delete the large file", [("worker1", f"rm -f {KUMA}/qa-lab.bin"), MEASURE]), undo=[("worker1", f"rm -f {KUMA}/qa-lab.bin"), MEASURE],
         line=("Size of its volume", " MB", 'homecloud_volume_used_bytes{claim="uptime-kuma"} / 1048576'), facts=[("Volume", "worker1", f"du -sm {KUMA} | cut -f1 | sed 's/$/ MB/'")]),

    # ------------------------------------------------------------------------------ Security and keys
    dict(id="leak", group="Security and keys", title="Pods get around the VPN", alert=("VpnLeak", {"namespace": "apps"}),
         what="A bad network policy opens the namespace apps, and two idle pods run in it. They really reach the simulated internet with the address of the house.",
         expect="Stop the namespace in Handrail first. Then remove the bad policy here, and let Handrail test the lockdown. After that it offers to start what was stopped.",
         start=[apply(LEAK), ("control", "kubectl rollout status deployment/qa-leak -n apps --timeout=90s"), ("control", VPN_STATUS + "'{\"status\":{\"testedAt\":null}}'")],
         fix=("Remove the bad policy", [("control", "kubectl delete networkpolicy qa-leak -n apps --ignore-not-found")]),
         undo=[("control", "kubectl delete networkpolicy/qa-leak deployment/qa-leak -n apps --ignore-not-found"), ("control", VPN_STATUS + "'{\"status\":{\"testedAt\":null}}'")],
         line=("The last test found a leak", "", 'homecloud_vpn_egress_leak{namespace="apps"}'), facts=[]),
    dict(id="untested", group="Security and keys", title="The VPN lockdown was not tested for 2 days", alert=("VpnNotTested", {"namespace": "apps"}),
         what="The date of the last answer about the namespace apps is set back by 2 days. The lockdown itself is fine.",
         expect="Handrail should offer to test it again. The test really runs, and ends the alert.",
         start=[("control", VPN_STATUS + "\"{\\\"status\\\":{\\\"answeredAt\\\":\\\"$(date -u -d @$(($(date +%s) - 172800)) +%Y-%m-%dT%H:%M:%SZ)\\\"}}\"")],
         undo=[("control", VPN_STATUS + "'{\"status\":{\"testedAt\":null}}'")],
         line=("Hours since the last answer", " h", '(time() - homecloud_vpn_egress_answered_timestamp_seconds{namespace="apps"}) / 3600'), facts=[]),
    dict(id="vpn", group="Security and keys", title="ProtonVPN does not accept the key", alert=("CredentialNotWorking", {"name": "protonvpn"}),
         what="The VPN server stops answering, and the operator checks the key again. To the cluster that looks the same as a rejected key.",
         expect="Handrail should suggest a new key, with instructions. Other alerts can follow, because updates and uploads go through the VPN.",
         start=[("internet", "vpn off"), ("control", CREDENTIAL + "--subresource=status --type=merge -p '{\"status\":{\"verified\":\"Pending\"}}'")],
         fix=("Let the VPN server answer again", [("internet", "vpn on"), ("control", CREDENTIAL + "--subresource=status --type=merge -p '{\"status\":{\"verified\":\"Pending\"}}'")]),
         undo=[("internet", "vpn on"), ("control", CREDENTIAL + "--subresource=status --type=merge -p '{\"status\":{\"verified\":\"Pending\"}}'")],
         line=("The key works", "", 'homecloud_credential_verified{name="protonvpn"}'), facts=[]),
    dict(id="expiring", group="Security and keys", title="The VPN key expires soon", alert=("Expiring", {"name": "protonvpn"}),
         what="The reminder for the VPN key is moved from 30 to 400 days before its end, so it is due now.",
         expect="Handrail should show when it ends, and how to replace it.",
         start=[("control", CREDENTIAL + "--type=merge -p '{\"spec\":{\"remindBefore\":\"400d\"}}'")], undo=[("control", CREDENTIAL + "--type=merge -p '{\"spec\":{\"remindBefore\":\"30d\"}}'")],
         line=("Days until the reminder", " days", '(homecloud_credential_remind_timestamp_seconds{name="protonvpn"} - time()) / 86400'), facts=[]),
    dict(id="unknown", group="Security and keys", title="A key without an expiry date", alert=("ExpiryUnknown", {"name": "qa-lab"}),
         what="A new key is registered with a typing mistake in its name, so Vaultwarden does not know it.",
         expect="Handrail should say that the date is missing. It does not know this key, so the mistake has to be corrected by hand.",
         start=[apply(UNKNOWN)], fix=("Remove the wrong entry", [("control", "kubectl delete expiringcredential qa-lab -n vpn --ignore-not-found")]),
         undo=[("control", "kubectl delete expiringcredential qa-lab -n vpn --ignore-not-found")], line=("Its date is known", "", 'homecloud_credential_expiry_known{name="qa-lab"}'), facts=[]),
    dict(id="certificate", group="Security and keys", title="A certificate does not renew", alert=("CertificateNotRenewed", {"name": "qa-lab"}),
         what="A new certificate is made that lasts 20 days and renews in its last hour. The alert starts at 21 days.",
         expect="Handrail should show the days left and that cert-manager runs. A restart of it does not help here.",
         start=[apply(CERTIFICATE)], fix=("Remove the bad certificate", [("control", "kubectl delete certificate qa-lab -n monitoring --ignore-not-found")]),
         undo=[("control", "kubectl delete certificate/qa-lab secret/qa-lab-certificate -n monitoring --ignore-not-found")],
         line=("Days left", " days", '(certmanager_certificate_expiration_timestamp_seconds{name="qa-lab"} - time()) / 86400'), facts=[]),
    dict(id="logins", group="Security and keys", title="Wrong passwords on Vaultwarden", alert=("FailedLogins", {"page": "vaultwarden"}),
         what="The simulated laptop tries 8 wrong passwords on Vaultwarden, through Tailscale.",
         expect="Handrail should show the address, and that no login worked. Its buttons for Tailscale need a login that QA does not have. The alert ends by itself after 10 minutes.",
         start=[("laptop", "grep -q vaultwarden.homecloud /etc/hosts || echo '100.93.219.32 vaultwarden.homecloud.internal' >> /etc/hosts; for i in 1 2 3 4 5 6 7 8; do "
                 "wget -q -O /dev/null --no-check-certificate --post-data 'grant_type=password&username=somebody@example.com&password=wrong&scope=api&client_id=web&deviceType=9&deviceIdentifier=qa-lab&deviceName=qa-lab' "
                 "https://vaultwarden.homecloud.internal/identity/connect/token 2>&1 | tail -1; done; true")],
         undo=[], line=("Refused requests per minute", "", 'sum(rate(traefik_service_requests_total{code=~"4..",service=~".*vaultwarden.*"}[2m])) * 60'), facts=[]),
    dict(id="falco", group="Security and keys", title="A program does something suspicious", alert=("SuspiciousActivity", {"rule_name": "Terminal shell in container"}), made_up=True,
         what="Falco needs too much memory for this simulation. So worker1 reports that one of its rules was hit 3 times.",
         expect="Handrail should ask you to judge the event. Its list of events stays empty, because no Falco wrote one.",
         start=reading("worker1", "falco", 'falcosecurity_falco_rules_matches_total{rule_name="Terminal shell in container",priority="4",source="syscall"} 3'), undo=no_reading("worker1", "falco"),
         line=("Times the rule was hit", "", 'sum(falcosecurity_falco_rules_matches_total)'), facts=[]),

    # ------------------------------------------------------------------------------ Backups and updates
    dict(id="backup", group="Backups and updates", title="AWS rejects the key of the SSD backup", alert=("BackupFailed", {"backup": "SSD apps backup"}),
         what="The simulated AWS refuses every key, and the backup of the SSD runs with one new file. It tries twice, which takes about 2 minutes.",
         expect="Handrail should find the rejected key in the log. Let AWS accept the key again here, and then run the backup again from Handrail.",
         start=[("internet", "aws off"), ("master", "mkdir -p /mnt/ssd/filebrowser/data && date > /mnt/ssd/filebrowser/data/qa-lab.txt && systemctl start --no-block homecloud-backup@ssd")],
         fix=("Let AWS accept the key again", [("internet", "aws on")]),
         undo=[("internet", "aws on"), ("master", "rm -f /mnt/ssd/filebrowser/data/qa-lab.txt; systemctl reset-failed homecloud-backup@ssd 2> /dev/null; systemctl start homecloud-backup@ssd")],
         line=("The last backup worked", "", 'homecloud_backup_success{backup="SSD apps backup"}'), facts=[("Backup", "master", "systemctl is-active homecloud-backup@ssd")]),
    dict(id="late", group="Backups and updates", title="Actual was not backed up for 40 hours", alert=("BackupLate", {"service": "Actual"}),
         what="The date of the last backup of Actual is set back by 40 hours.", expect="Handrail should offer to run that backup again. It really runs, on the VM.",
         start=[older("vm", f"{METRICS}/backup-actual.prom", "homecloud_backup_last_success_timestamp_seconds", "40 hours")], undo=[("vm", "systemctl start homecloud-backup@actual")],
         line=("Hours since the last backup", " h", '(time() - homecloud_backup_last_success_timestamp_seconds{backup="Actual backup"}) / 3600'), facts=[("Backup", "vm", "systemctl is-active homecloud-backup@actual")]),
    dict(id="restore", group="Backups and updates", title="The photos cannot be restored", alert=("RestoreTestFailed", {"test": "Immich"}),
         what="The copy of the Immich database is moved away, and the monthly restore test runs.",
         expect="Handrail should show that there is no copy, and offer to test again. That works once you have put the copy back.",
         start=[("vm", f"[ -f {DUMP} ] && mv {DUMP} {DUMP}.qa-lab; systemctl start homecloud-restore-test@immich; true")],
         fix=("Put the copy back", [("vm", f"if [ -f {DUMP}.qa-lab ]; then if [ -f {DUMP} ]; then rm {DUMP}.qa-lab; else mv {DUMP}.qa-lab {DUMP}; fi; fi")]),
         undo=[("vm", f"if [ -f {DUMP}.qa-lab ]; then if [ -f {DUMP} ]; then rm {DUMP}.qa-lab; else mv {DUMP}.qa-lab {DUMP}; fi; fi; systemctl start homecloud-restore-test@immich")],
         line=("The last restore test worked", "", 'homecloud_restore_test_success{test="Immich"}'), facts=[("The copy", "vm", f"[ -f {DUMP} ] && echo there || echo missing")]),
    dict(id="restore-late", group="Backups and updates", title="No restore test for 41 days", alert=("RestoreTestLate", {"test": "Immich"}),
         what="The date of the last restore test is set back by 41 days.", expect="Handrail should offer to test the restore now. It really restores the copy into an empty database.",
         start=[older("vm", f"{METRICS}/restore-test-immich.prom", "homecloud_restore_test_last_success_timestamp_seconds", "41 days")], undo=[("vm", "systemctl start homecloud-restore-test@immich")],
         line=("Days since the last test", " days", '(time() - homecloud_restore_test_last_success_timestamp_seconds{test="Immich"}) / 86400'), facts=[]),
    dict(id="patch", group="Backups and updates", title="The patching of worker1 fails", alert=("PatchFailed", {"node": "worker1"}),
         what="worker1 is asked to install a version of Kubernetes that is too new, which its script refuses. Nothing is installed.",
         expect="Handrail should show the reason, and offer to start the patching. Careful: that is the real one. It updates and restarts every Pi, and takes QA down for a while.",
         start=[save("worker1", PATCH), ("worker1", "systemctl reset-failed homecloud-patch-run 2> /dev/null; systemd-run --quiet --wait --collect --unit homecloud-patch-run /usr/local/sbin/homecloud-patch run k3s v1.99.0+k3s1; cat " + PATCH)],
         undo=[put_back("worker1", PATCH)], line=("The last patching worked", "", 'homecloud_patch_success{instance="worker1:9100"}'), facts=[]),
    dict(id="patch-late", group="Backups and updates", title="postgres was not patched for 41 days", alert=("PatchLate", {"node": "postgres"}),
         what="postgres reports that its last patching was 41 days ago.", expect="Handrail should offer to start the patching. Careful: that is the real one, as above.",
         start=[save("postgres", PATCH), ("postgres", f"printf 'homecloud_patch_success 1\\nhomecloud_patch_last_success_timestamp_seconds %s\\n' $(date -d '41 days ago' +%s) > {PATCH}; chmod 644 {PATCH}")],
         undo=[put_back("postgres", PATCH)], line=("Days since the last patching", " days", '(time() - homecloud_patch_last_success_timestamp_seconds{instance="postgres:9100"}) / 86400'), facts=[]),
    dict(id="vm-update", group="Backups and updates", title="The nightly update of the VM fails", alert=("VMUpdateFailed", {}), made_up=True,
         what="The nightly update is not part of this simulation. So the VM only reports that it failed.",
         expect="Handrail should look at the VM. Its update button cannot work here, so this shows how it reports a button that fails.",
         start=reading("vm", "update", "homecloud_update_success 0"), undo=no_reading("vm", "update"), line=("The last update worked", "", 'homecloud_update_success{instance="vm:9100"}'), facts=[]),

    # ------------------------------------------------------------------------------ Monitoring and services
    dict(id="heartbeat", group="Monitoring and services", title="The VM does not hear the cluster", alert=("HeartbeatNotReceived", {}),
         what="The service that listens for the sign of life is stopped on the VM, and the last one set back by 31 minutes.",
         expect="Handrail should see that the VM does not listen. Its button updates the VM, which cannot work here, so start the service by hand.",
         start=[("vm", "systemctl stop homecloud-heartbeat"), older("vm", f"{METRICS}/heartbeat.prom", "homecloud_heartbeat_last_received_timestamp_seconds", "31 minutes")],
         fix=("Start the service on the VM", [("vm", "systemctl start homecloud-heartbeat")]), undo=[("vm", "systemctl start homecloud-heartbeat")],
         line=("Minutes since the last sign of life", " min", '(time() - homecloud_heartbeat_last_received_timestamp_seconds) / 60'), facts=[("Heartbeat", "vm", "systemctl is-active homecloud-heartbeat")]),
    dict(id="database", group="Monitoring and services", title="Handrail loses its database", alert=("HandrailNoDatabase", {}),
         what="PostgreSQL is stopped. The Pi goes on.",
         expect="Handrail has to work without it, and offer to restart the postgres Pi. It cannot remember what you press meanwhile, so the button may be missing below.",
         start=[("postgres", "systemctl stop postgresql@17-main postgresql")], undo=[("postgres", "systemctl start postgresql postgresql@17-main")],
         line=("Handrail reaches its database", "", "handrail_database_up"), facts=[("PostgreSQL", "postgres", "systemctl is-active postgresql@17-main")]),
    dict(id="operator", group="Monitoring and services", title="The HomeCloud operator is gone", alert=("OperatorDown", {}),
         what="The operator is scaled to 0. Nothing tests the VPN or watches the volumes any more.",
         expect="Handrail should notice that it is not running. A restart of nothing does nothing, so start it by hand.",
         start=[("control", "kubectl scale deployment homecloud-operator -n homecloud --replicas=0")], fix=("Scale it back to 1", [("control", "kubectl scale deployment homecloud-operator -n homecloud --replicas=1")]),
         undo=[("control", "kubectl scale deployment homecloud-operator -n homecloud --replicas=1")], line=("The operator answers", "", 'sum(up{job="homecloud-operator"}) or vector(0)'), facts=[]),
    dict(id="kyverno", group="Monitoring and services", title="Kyverno does not start", alert=("SecurityServiceDown", {"what": "kyverno"}),
         what="Kyverno needs too much memory for this simulation. A stand-in with its name is installed, with an image that does not exist.",
         expect="Handrail should show the pod that cannot load its image. A restart does not help, since the image stays wrong.",
         start=[apply(KYVERNO)], fix=("Remove the stand-in", [("control", "kubectl delete deployment kyverno-admission-controller -n kyverno -l qa-lab=yes 2> /dev/null; kubectl delete deployment -n kyverno -l qa-lab=yes")]),
         undo=[("control", "kubectl delete deployment -n kyverno -l qa-lab=yes")], line=("Kyverno pods that are missing", "", 'kube_deployment_spec_replicas{deployment="kyverno-admission-controller"} - kube_deployment_status_replicas_available'), facts=[]),
    dict(id="setup", group="Monitoring and services", title="Uptime Kuma is down", alert=("HomeServiceIncomplete", {"name": "ntfy", "part": "Check"}),
         what="Uptime Kuma is scaled to 0, so the operator cannot make the uptime checks. The tile of ntfy moves by one place, because the operator looks again when something changes.",
         expect="One cause, and an alert for each of 28 services. Handrail should see in each that Uptime Kuma was stopped. Its restart button refuses, because there is nothing to restart.",
         start=[("control", "kubectl scale deployment uptime-kuma -n monitoring --replicas=0 && sleep 5 && kubectl patch homeservice ntfy -n monitoring --type=merge -p '{\"spec\":{\"home\":{\"order\":181}}}'")],
         fix=("Start Uptime Kuma", [("control", "kubectl scale deployment uptime-kuma -n monitoring --replicas=1 && kubectl rollout status deployment/uptime-kuma -n monitoring --timeout=8m; kubectl patch homeservice ntfy -n monitoring --type=merge -p '{\"spec\":{\"home\":{\"order\":180}}}'")]),
         undo=[("control", "kubectl scale deployment uptime-kuma -n monitoring --replicas=1 && kubectl rollout status deployment/uptime-kuma -n monitoring --timeout=8m; kubectl patch homeservice ntfy -n monitoring --type=merge -p '{\"spec\":{\"home\":{\"order\":180}}}'")],
         line=("Services that are not set up completely", "", "count(homecloud_home_service_created == 0) or vector(0)"), facts=[]),
]

# So that a missing alert is no surprise. Shown at the end of the list
NOT_HERE = [
    ("DiskReadOnly", "Linux keeps showing the failed drive as writable here"),
    ("DiskTestFailed, DiskErrors", "The disk test skips the drives of this simulation, which are files and not in /dev"),
    ("PatchingStopped", "Needs a real run of the monthly patching that fails halfway"),
    ("VolumeNotMeasured", "Needs 30 minutes without a measurement"),
    ("LogFlood, OldLogsNotDeleted", "Need 500 MB of logs, or a day of waiting"),
    ("HandrailDown", "You could not see it in Handrail"),
    ("Watchdog", "It always fires, and Handrail hides it"),
]
BY_ID = {s["id"]: s for s in SCENARIOS}
assert len(BY_ID) == len(SCENARIOS)
