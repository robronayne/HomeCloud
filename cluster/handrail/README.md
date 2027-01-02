# Handrail

Open **https://handrail.homecloud.internal** to triage HomeCloud incidents, review automatic checks and choose a targeted repair from your phone.

[![Handrail finds why two alerts fired, repairs both, and checks that they recovered](HandrailShowcase.gif)](HandrailShowcase.mp4)

*Two incidents from alert to recovery: a metrics service that stopped, and a backup that is overdue. Select the picture for the [video](HandrailShowcase.mp4) in full size.*

```
your phone ──► Handrail ──┬─► Prometheus, Loki, Alertmanager    checks
    ▲                     ├─► Kubernetes                        checks, and buttons with few permissions
    │                     ├─► the Pis and the VM, over SSH      a list of commands, and nothing else
  ntfy ◄── Alertmanager ──┴─► PostgreSQL                        what happened, and what you did
```

| Page | What it shows |
|---|---|
| **Incidents** | Search the inbox, see how many alerts were triggered in each of the last 24 hours, and open an incident for diagnostics, topology, remedies and command evidence. |
| **History** | Inspect the latest commit and recent infrastructure changes. Expand an automation for its reported outcome and evidence. |
| **Settings** | Change inbox order, activity chart, compact rows, short logs, snooze duration, appearance and time zone on this device. Dark is the default. |

### Snoozing notifications

Use the crossed bell on an inbox row. The default scope matches that incident's labels. Choosing the entire alert type matches its Alertmanager alertname on every host, including new occurrences. Choose 30 minutes, 1 hour, 4 hours or 8 hours. The Snoozed filter shows active matching incidents. Use the bell there to resume a matching Handrail snooze before it expires.

Alertmanager silences affect all matching receivers, including ntfy and the Handrail webhook. Monitoring continues. Previously delivered messages stay on the phone. An alert that started and ended while snoozed is missing from the 24-hour chart, because nothing told Handrail about it. The local preview only changes its own browser session.

### Marking an alert as resolved

When no button can repair an alert, such as one about security, its page has another button: **Mark as resolved**. Use it once you have looked into it. The alert moves to Resolved and sends no more messages **until it is over**, as with [closing](#closing-an-alert). It repairs nothing.

For a Falco alert, that also covers new matches of the same rule on the same Pi, until there was none for about 25 minutes.

### Closing an alert

The **X** beside an alert under Snoozed or Resolved removes it from both lists. An open alert has no X: snooze it first, or [mark it as resolved](#marking-an-alert-as-resolved).

Only the lists forget it. The database keeps every alert, and Handrail is not allowed to delete any. So the activity chart, which counts each alert in the hour in which it was triggered, stays the same whatever you close.

| What you close | What happens |
|---|---|
| A resolved alert | It disappears from the list |
| **Close all**, under Resolved | The whole list disappears, also the ones that do not fit on the page |
| A snoozed alert that still fires | It disappears and sends no more messages **until it is over**. When the same problem comes back after that, you get a new alert |

Closing fixes nothing. After a failed patching, for example, that Pi is not updated until the next one works. So an alert that still fires after 35 days comes back.

Alertmanager forgets its silences when it restarts. Handrail puts them back within about a minute, so one more message can get through. It needs its database for that. The next occurrence is only recognized once the alert was away for 15 minutes, because a restart of Prometheus looks the same.

An alert stays closed when only its severity or priority changes, such as after a deploy. So it also stays quiet if it becomes a P1.

### Credential rotation

Credential checks can link to the provider and Vaultwarden for manual rotation. Automatic vault saves require HTTPS on the phone and a separately provisioned, item-restricted HTTPS writer configured through HANDRAIL_VAULT_WRITER_URL or the keys URL. HANDRAIL_VAULT_CA_FILE optionally names a trusted CA file. The existing Bitwarden CLI reader is privileged and must stay restricted to External Secrets. Verify that the affected service accepts a replacement before retiring the previous credential.

## What the Buttons Can Do

A button runs a fixed command. Nowhere can you type one. While it runs, you see each line of its output and how long it takes, on the incident page. It goes on if you lock the phone. A single click starts the action. Disruptive actions show their impact beside the button.

| Where | What |
|---|---|
| Kubernetes | Restart the services in a list. Stop and start the namespaces `apps`, `argo` and `portainer`. Take a Pi out of service and put it back. Test the VPN lockdown. Load secrets again. Deploy `main` now. Back up the passwords. Start the patching. Quiet a Pi, or one alert |
| The Pis | Restart a Pi, or Kubernetes on it. Check a disk. Back up. Look at its health, certificates, damaged files and disk log |
| The VM | Restart a container in a list. Back up, update, and patch |

**Three things keep it at that**, also if someone takes over the pod:

1. Its [Kubernetes account](../helm/handrail/templates/rbac.yaml) cannot read secrets, start pods, or run anything inside one
2. [Rules in Kubernetes itself](../helm/handrail/templates/admission.yaml) look at each change. It can restart Vaultwarden, but not give it another image. It can start the backup, but only exactly as the schedule does
3. On the Pis and the VM, its SSH key starts [one script](../ansible/roles/handrail/files/homecloud-handrail.sh), whatever is asked for. The script knows the commands above and refuses the rest

`bin/test permissions` and `bin/test remote` try all of this, on a real Kubernetes and a real SSH server.

**Whoever has the password can press the buttons.** It is asked once a month on each device. Wrong passwords send the [same alert](../helm/loki/README.md#alerts) as on every other page. Command records are stored separately from the infrastructure change list.

### Diagnostic output

SSH and kubectl checks show the command above its output. The Pi and VM scripts use an ASCII record separator before each command so Handrail can display separate prompts without matching them against error patterns. Older scripts fall back to the SSH request. Update both Ansible roles alongside the app for detailed prompts. Loki queries use a LogQL prompt.

Read-only kubectl tables complement the Kubernetes API checks. The recovery rules use the original check results. The tables require no additional permissions.

## Setting It Up

1. Add two **Login** items in Vaultwarden, in the [shared collection](../helm/cluster-secrets/README.md#2-add-the-items). Let Vaultwarden generate both passwords. Also add `handrail-tailscale`, as [below](#tailscale):

   | Item name | Password |
   |---|---|
   | `handrail-login` | For the page. At least 12 characters |
   | `handrail-database` | For PostgreSQL. You never type it |

   Do this before the chart is deployed, or Flux reports an error until they are there. Handrail starts once both have arrived, within about 20 minutes

2. Create its database, and let it reach the Pis:

   ```bash
   cd cluster/ansible
   ansible-playbook playbooks/deploy_handrail.yaml
   ```

3. Let it reach the VM. From the same Mac, because this needs `kubectl`:

   ```bash
   cd vm/ansible
   ansible-playbook playbooks/site.yaml --tags handrail
   ```

4. On your phone, open https://handrail.homecloud.internal in Safari, sign in, and choose **Share → Add to Home Screen**

Open an incident to verify the service map and check results. A remediation button is shown only when a diagnostic rule matches an allowed target.

The logs of the machines reach Grafana once [Fluent Bit](../helm/fluent-bit/README.md) has its new settings: run `deploy_fluent_bit.yaml` in `cluster/ansible`, and `site.yaml --tags monitoring` in `vm/ansible`.

Run step 2 again after a Pi got a new card, or after changing `handrail-database`. Run step 3 again after rebuilding the VM.

### Tailscale

The buttons that sign a device out or remove it need a login of their own:

1. On [Trust credentials](https://login.tailscale.com/admin/settings/trust-credentials) in Tailscale, choose **Credential → OAuth**
2. Under **Devices**, choose **Write** for **Core**, and the tag `tag:homecloud`. Leave everything else off
3. Choose **Generate credential**. Keep the page open, because it shows the secret only once
4. In Vaultwarden, add the **Login** item `handrail-tailscale` to the shared collection, with the client ID as username and the client secret as password
5. Once `kubectl get externalsecret handrail-tailscale -n monitoring` says `SecretSynced`, restart Handrail. Only the first time, later changes do it for you:

   ```bash
   kubectl rollout restart -n monitoring deploy/handrail
   ```

**This login can sign out and remove every device on the tailnet**, also the cluster and the VM.

| Button | Scope in Tailscale |
|---|---|
| Sign the device out, remove the device | `devices:core` |
| Suspend a user, restore a user | Also `users`. It can delete people and change their roles too, so it is left out above |
| Create an auth key | Also `auth_keys`. Useful only with the [vault writer](#credential-rotation) |

To add a scope later, make a new credential, replace both fields of the item, and revoke the old one. Without the scope, such a button fails and changes nothing.

## Logs

Open **Services - Handrail** in [Grafana](https://grafana.homecloud.internal) when a check or a button did not work. It shows what was pressed, each step, and why something failed.

| Panel | What it answers |
|---|---|
| **Buttons, Step by Step** | Who pressed what, how far it came, and how it ended |
| **Why It Failed** | Everything that did not work, in buttons and in checks. Open a line for the output, the exit code and the time |
| **On the Machines** | What the Pis and the VM wrote down themselves, also when the connection was lost meanwhile |

Each failure says where it happened, in `failed_at`:

| `failed_at` | What it means | Where to look |
|---|---|---|
| `remote host` | The machine was reached, and the command did not work there | `machine`, `exit` and `output` of that line, then **On the Machines** |
| `connection` | SSH did not get there, or the machine refused the key | Whether the machine is on. After a new card, run [step 2](#setting-it-up) again |
| `kubernetes` | Kubernetes refused it, or did not answer | `output`. `Forbidden` is a permission in [`rbac.yaml`](../helm/handrail/templates/rbac.yaml) |
| `handrail` | A step stopped by itself, or it is a mistake in the app | `reason`, and the `error` with its line in the code |
| A service, such as `prometheus` or `loki` | It did not answer a question | That service |

To see everything about one button, copy its `command` ID into **Search**. In **Explore**, the same is:

```
{service="handrail"} | json | command="<the ID>"
{service="handrail", job="handrail"} | json | failed_at="remote host" | machine="worker2"
```

Each line is JSON with a `level`, an `event` such as `command.failed`, a `message`, and fields. Passwords and keys are never in it: they are replaced by `(hidden)`. Commands that only look, and worked, are left out. To see those too, set `logLevel: debug` in the [chart's values](../helm/handrail/values.yaml).

**Without Grafana**, the same lines are in `kubectl logs -n monitoring deploy/handrail`, and on a Pi or the VM in `journalctl -t homecloud-handrail`. Loki keeps them as long as [all other logs](../helm/loki/README.md).

## Adding an Alert

Each alert belongs to one class in [`responses/`](app/services/responses). [`base.rb`](app/services/responses/base.rb) explains how one is written: the checks, the causes in the order in which they are tried, and the button for each. The tests fail for an alert that has none.

Steps that no button can do are Markdown files beside what they are about, such as [replacing a card](../boot/replace-card.md). Add one to [`guide.rb`](app/models/guide.rb), name it as the `guide` of a cause, and the incident links to it. They are on GitHub, because you may need them while the cluster is down.

## Making a Change

| Folder | Contents |
|---|---|
| `app/services/responses/` | One class for each kind of incident: what to check, what the results mean, and which button fits |
| `app/services/checks/` | One small class for each kind of check |
| `app/services/actions/` | One class for each button. Its permissions are elsewhere, see below |
| `app/models/` | What the pages show, and the tables |
| `config/handrail.yml` | Settings for running it on your Mac. In the cluster, they are `config` in the [chart's values](../helm/handrail/values.yaml) |
| `../postgres/databases/handrail/` | The tables, which Ansible creates |

1. Change the code
2. Run the [tests](#testing)
3. Merge to `main` with a commit message that starts as [below](#versions). GitHub runs all tests again and releases the next version, and Flux installs it

A change of the [chart](../helm/handrail) itself is live a few minutes after the merge, and the new image about 15 minutes later. So a chart must also work with the image before it.

**A new button** also needs a permission in [`rbac.yaml`](../helm/handrail/templates/rbac.yaml), a rule in [`admission.yaml`](../helm/handrail/templates/admission.yaml) if that permission allows more than the button does, and a line in [`permissions.sh`](../helm/handrail/tests/permissions.sh). For a Pi or the VM, add it to the script and to [`inside.sh`](test/remote/inside.sh).

### Versions

You never write a version. After each merge that changes the app, [GitHub](../../.github/workflows/docker-build-handrail.yml) looks at the commits since the last release, and takes the highest that fits:

| A commit starts with | Release | Example |
|---|---|---|
| `feat!:`, `fix!:` or another type with `!`, or its text has `BREAKING CHANGE:` | Major | 1.4.2 → 2.0.0 |
| `feat:` | Minor | 1.4.2 → 1.5.0 |
| Anything else, such as `fix:` | Patch | 1.4.2 → 1.4.3 |

With or without a scope, such as `feat(handrail):`. Use a major one when something has to be done by hand, such as running Ansible before the merge. If you squash the commits of a pull request, its title is what counts.

Each release is a tag such as `handrail-v1.5.0`, an image with that version, and an entry under [Releases](https://github.com/robronayne/HomeCloud/releases) with its commits. Last, GitHub writes the version into [`Chart.yaml`](../helm/handrail/Chart.yaml) on `main`, which makes Flux install it. Run `git pull` before your next change, because of that commit.

Changes of only the tests, the simulation or this page release nothing. Every pull request says which version it becomes, under **Handrail Version Check**. To see it yourself: `cluster/handrail/bin/next-version`

If a release fails, open it under **Actions** and choose **Re-run failed jobs**. It goes on with the same version.

**To go back**, revert the change. That is a new release too.

## Why It Is Made Like This

- **No job queue and no WebSockets.** Rails would normally use Solid Queue and Action Cable for commands that run in the background. Both need the database, and the buttons have to work without it. Commands run in the one process of the app, and the page asks for news every second
- **So it is one pod**, and a new version cuts off a command that is running. The command record captures the interruption, and Kubernetes, the Pi or the VM finishes what it started
- **The history has no backup.** It only helps to see what happened before

## Testing

### Automated Tests

```bash
cd cluster/handrail
bin/test                   # All suites, at the same time
bin/test unit remote       # Only these
```

It needs Docker and Helm, and nothing else: no Ruby, no cluster and no passwords. The first run builds an image, which takes a few minutes. Each suite prints `passed`, or `FAILED` with its output.

| Suite | What it tests |
|---|---|
| `unit` | The app by itself, with everything around it faked |
| `integration` | The app with a real PostgreSQL, set up with the files that Ansible uses |
| `permissions` | What the buttons may do in Kubernetes, and what they must not, on a real API |
| `remote` | What the SSH key may do on the Pis and the VM, with a real SSH server |
| `image` | The image itself, started as in the cluster |
| `security` | Known mistakes in the code, with Brakeman |

While Docker Hub refuses downloads, take the images from elsewhere:

```bash
export RUBY_IMAGE=mirror.gcr.io/library/ruby:3.4.13-slim-trixie POSTGRES_IMAGE=mirror.gcr.io/library/postgres:17-alpine
export DEBIAN_IMAGE=mirror.gcr.io/library/debian:trixie-slim K3S_IMAGE=mirror.gcr.io/rancher/k3s:v1.37.4-k3s1
```

**On GitHub**, [`test-handrail.yml`](../../.github/workflows/test-handrail.yml) runs every suite on each pull request to `main` that changes the app, its chart, its access to the machines, its tables, the chores with a date or an alert. After the merge they [run again on `main`](../../.github/workflows/docker-build-handrail.yml), and no image is built unless all of them pass.

**From the alert to the recovery**, the [simulation](sim/README.md) causes every alert in a small simulated HomeCloud, and walks through Handrail as a person would:

```bash
cd cluster/handrail/sim
bin/sim build              # Once, and after each change of the app
bin/sim verify PiDown      # One alert. "all" takes everything
```

GitHub runs all of it with the suites above. It also runs the tests of the test page and the drills, which need no Docker:

```bash
python3 -m unittest discover qa/lab
python3 -m unittest discover -s qa -p 'test_handrail*'
```

### Testing by Hand

| | What you see | Needs |
|---|---|---|
| The preview, below | The pages, with made-up incidents and output | 1 minute |
| [`bin/sim up PiDown`](sim/README.md#trying-it-yourself) | The real app and one real alert, in a simulated HomeCloud | 0.7 GB of memory |
| [The test page of QA](../../qa/README.md#testing-handrail-by-hand) | Real faults in a copy of the whole infrastructure, and the repair | 15 minutes to set up, and 4 GB |

For a change of the pages, the preview is enough. Before a release, go through the test page of QA.

**The preview:**

1. Build the image for the tests, and start the preview:

   ```bash
   cd cluster/handrail
   bin/test unit
   bin/preview
   ```

2. Open http://127.0.0.1:3210 for sample incidents, or http://127.0.0.1:3210/maps for all service maps
3. Open an incident, wait for its checks, and press the button under the likely cause. The steps, the output and the graphs follow, and the incident moves to **Resolved**
4. Snooze an incident with the crossed bell, find it under **Snoozed**, and resume or close it there
5. Look at **History** and **Settings**, in light and dark, and in a window as narrow as a phone
6. Stop it with `docker stop handrail-preview`

To try it on a phone in your home Wi-Fi, set `PREVIEW_LAN` to this Mac's private Wi-Fi address when you start the preview.

The preview uses a separate test entry point in `test/preview.ru`. Alerts, history, time series and command output are synthetic. Each browser tracks its own simulations. Use Settings to reset the sample alerts. No account, SSH keys, cluster connection or database are needed. The Pi-hole standby is an example.

The regular signed-in app reads existing response checks into `IncidentMap`. The diagram represents dependencies involved in the check. Select a node for its evidence. An unknown result stays unknown. A host with missing metrics needs both a failed peer probe and unavailable SSH to appear down. Actions use the existing command registry and revalidate the incident, recommendation and target on submission.
