# Handrail Fault Drills

For a terminal instead of the [test page](README.md#testing-handrail-by-hand), which has more scenarios.

Use these from the repository root against the **running local homecloud-qa Docker Compose project**. Run `bin/qa setup` and `bin/qa handrail` in `qa/` first. The preview on port 3210 is scripted and never shows these events. Start `bin/qa lab`, and open the Handrail of QA at `http://127.0.0.1:3400`.

Each drill changes one condition. The script never sends alerts to Alertmanager, modifies alert rules, or writes synthetic metrics. It checks the Compose project and service labels before entering any guest. Use one drill at a time on an otherwise healthy, idle QA environment. Avoid concurrent patching or a QA reset. Keep a terminal available for cleanup.

| Case | Actual change | Rule and normal timing | Recovery |
|---|---|---|---|
| media | Allocate an unlinked temporary file up to 89% used on the VM's dedicated 2 GiB media image. | DiskAlmostFull, above 85% for 15 min. The storage group evaluates every 5 min. | Run restore to release the reservation. It also expires after 30 min. No user media should be removed. |
| exporter | Stop node_exporter on the QA PostgreSQL host. Leave the database running. | PiDown after 3 min of missing scrapes. | Use **Restart the metrics service** in Handrail, which needs the scripts of `bin/qa handrail`. It must not offer a reboot. Run restore even after success to cancel the fallback timer, which would start the exporter after 12 min. |
| worker | Cordon a Ready, schedulable worker1 without draining. | PiOutOfService after 1 hour. | Use the Handrail uncordon action. Run restore even after success to cancel the fallback timer, which would uncordon it after 75 min. |
| leak | Add a network policy to the namespace apps that undoes its VPN lockdown, and a deployment with two idle pods. Ask the operator for a test. | VpnLeak after 1 min, once the test answers. That takes up to 5 min. | See below. A timer removes both after 60 min. |

`bin/qa impatient` shortens the long waits to a minute. Thresholds stay the same. `bin/qa impatient off` brings the real ones back.

## Example

~~~sh
qa/bin/handrail-drill start media
qa/bin/handrail-drill status media
# Repeat status through pending, firing and arrival in Alertmanager.
# Inspect the incident, checks, service map, and actual graph in QA Handrail.
qa/bin/handrail-drill restore media
qa/bin/handrail-drill status media
~~~

Use the same three commands with exporter or worker. A timer is a fallback if the terminal closes. It can be lost if a machine is powered off. Confirm recovery even after automatic cleanup. The script refuses to restore a service or node without its own active recovery timer.

## Leak, stop and restore

The pods of the namespace really reach the simulated internet with the address of the house, so nothing about this alert is made up.

1. Run start leak. Wait for VpnLeak, and check in Handrail that the list names qa-leak as what would stop.
2. Use **Stop selected deployments**. Both pods have to be gone. The button must not come back, and a test is suggested next.
3. Run restore leak, which removes the bad policy, as a person would. Use **Test the VPN lockdown**.
4. While the alert is still there, Handrail offers **Start what was stopped**. It starts one pod and says that there were two, because the cluster allows its account no more than one.
5. Run clean leak.

## Acceptance criteria

1. Verify the baseline with status. Confirm no preexisting alert, active maintenance, silence, or unrelated owner of the condition.
2. Start the fault. Verify the host state changes and Prometheus goes pending, then firing. Wait for the exact alert and target in Alertmanager. Open the returned incident path in the QA app.
3. Compare checks and chart units against the target. Record the action offered, exact target, command result and independent effect. Never substitute a successful command exit or a scripted animation for a measured recovery.
4. Restore even after a failed assertion. Wait for an inactive rule, no matching alert in Alertmanager, and an entry under Resolved. Record a manual recovery separately from a repair performed by the app.
5. If testing with an accelerated QA configuration, record the shortened evaluation interval and hold times. Keep expressions and thresholds identical. The drill command uses the current timings.

The matching volume must be /drives/sda mounted as ext4 on /mnt/media. Root filesystems, database disks and arbitrary paths cannot be selected. This exercises the Linux mount inside the VM. Windows VHDX attachment and the host drive require separate testing.

## SSD backup rejection

The QA internet emulator can also reject the real backup client's request. It affects the shared QA storage emulator for the duration of the failed job. Only run it on idle QA with the emulator online and a healthy previous backup. Stay out of the production shell. Verify the job is idle and the correct local Compose project is running.

1. Put a new, harmless temporary marker file in the QA master's /mnt/ssd/filebrowser/data. Save its exact path. Without changed input the job can report success without sending anything.
2. In `qa/`, set up cleanup for the test marker and emulator switch. Use bin/qa internet aws off and run bin/qa enter master systemctl start homecloud-backup@ssd.service. Expect a failed job after its upload retries. Immediately restore bin/qa internet aws on even if a test assertion failed.
3. Verify the backup success metric is zero for SSD apps backup. Wait through the two-minute hold, confirm the failed regions in the job log, and inspect the Handrail recommendation. No credential needs replacement in this exercise.
4. Retry the same job with the emulator restored. Check the job result and updated object timestamps for both regions. Remove only the marker created for the drill and run the job again to return the backed-up content to its previous state. Verify the metric returns to one and the incident reaches Resolved.
