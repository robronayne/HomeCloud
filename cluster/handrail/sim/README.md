# Handrail Simulation

Starts a small simulated HomeCloud in Docker, causes an alert in it, and checks that Handrail finds the cause, offers the right button and repairs it. There is one scenario for each alert, with up to seven variants.

1. Something breaks in the simulated HomeCloud
2. The real rule in Prometheus or Loki fires, and the real Alertmanager sends it to Handrail
3. Handrail runs its checks and recommends a repair
4. The repair runs with the real `kubectl` and `ssh` of the image
5. The simulated HomeCloud recovers, the alert ends, and Handrail lists it under **Resolved**

It uses no real password, key or address, and cannot reach the real Pis. For one connected copy of everything, with a real Kubernetes, see [`qa/`](../../../qa/README.md).

## Running It

It needs Docker with Compose, and about 0.7 GB of memory for each scenario that runs at the same time.

```bash
cd cluster/handrail/sim
bin/sim doctor                          # Is everything there?
bin/sim list                            # The alerts, and the variants of each
bin/sim build                           # Once, and after each change of the app
bin/sim verify PiDown                   # All variants of one alert
bin/sim verify PiDown/exporter_only     # One variant
bin/sim verify all                      # Everything, four at a time
```

| Setting | What it does |
|---|---|
| `SIM_JOBS=1` | How many run at the same time. Use 1 or 2 on a computer with 8 GB |
| `SIM_BRIEF=1` | Prints only what failed |
| `SIM_SHARD=2/4` | Only the second quarter of the variants. [GitHub Actions](../../../.github/workflows/test-handrail.yml) splits them like this |
| `SIM_NET=10.42.199 SIM_TAILNET=100.64.99` | Other networks. **Needed while QA runs**, which has the same addresses |

The full report of each variant is in `reports/`, which git ignores.

### Trying It Yourself

```bash
bin/sim up PiDown exporter_only         # Starts one, and prints the address and the password
bin/sim logs handrail                   # What a container says
bin/sim down                            # Stops it, and forgets everything
```

Open `https://localhost:8443`, accept the certificate, and sign in. The alert comes within a minute. `http://localhost:8900` is the page of the simulator.

## What Is Real

| Part | |
|---|---|
| Handrail | **Real**: the image for the cluster, with the settings of the [chart](../../helm/handrail/values.yaml) |
| Prometheus, Loki, Alertmanager | **Real**, with the real [alerts](../../helm/prometheus/files/alerts.yaml) and [log rules](../../helm/loki/files/rules.yaml) |
| PostgreSQL | **Real**, with the tables and the user from [`cluster/postgres/`](../../postgres) |
| The Pis and the VM | Containers with a **real SSH server and the real script** of the Ansible role. `systemctl`, `journalctl` and `docker` are stand-ins |
| Kubernetes | Simulated. The real `kubectl` talks to it |
| Metrics of the machines, the operator and the jobs | Simulated, with the names and labels of the real ones |
| Tailscale, GitHub, the VPN, ntfy, the vault writer | Simulated |

Only waiting is shorter than in the cluster. Rules fire after 15 seconds, and everything is measured every 5 seconds. No expression or limit is changed, and Prometheus starts with 14 days of history.

**What it cannot show:** the permissions in Kubernetes, which [`bin/test permissions`](../README.md#automated-tests) tries on a real one, and what a command really does to a Pi. For that, use [QA](../../../qa/README.md#testing-handrail-by-hand).

## What a Verification Checks

1. **The alert** fires with the expected labels, and no other alert does
2. **The inbox** shows it after signing in, with its title and priority
3. **The diagnosis**: the result of each check, the likely cause, the finding and the service map
4. **The metrics**: Prometheus and Loki understood each query and had an answer, and Handrail asked for the metrics of the alert itself
5. **The button**: exactly the expected ones, for the right target. Another action, another target, an older occurrence, and a request without a login or token are refused
6. **The repair**: the right command arrived, and no secret is on a page, in the log or in the database
7. **The effect**: the alert ends, and opening it again offers nothing
8. **The record**: the command is in PostgreSQL, in Prometheus and in the log

Three suites are not about one alert: `healthy` (nothing fires), `history` (the History page) and `degraded` (each page while Prometheus, Loki, Alertmanager, Kubernetes or the VPN is away).

## Adding a Scenario

Each alert has a folder in `alerts/`. `bin/sim doctor` fails when one is missing.

- `compose.yaml` includes [`core.yaml`](stack/core.yaml), and Loki or the machines that the alert needs
- `scenario.yaml` says what breaks and what should happen:

```yaml
alert: PiOutOfService
family: pi_paused                      # The response in app/services/responses
title: "Node {node} is cordoned"       # Only if it is not the title of the rule. {} is a label
variants:
  manual_cordon:                       # The first one is the default
    summary: Someone cordoned worker2 by hand and forgot
    faults:                            # From world/faults.py
      - node_cordoned: {node: worker2, since: 40m}
    expect:
      labels: {node: worker2, severity: warning}
      checks: {ready: ok, open: waiting}
      likely: open                     # The check marked as the likely cause
      finding: /Ready but cordoned/    # Between slashes: a pattern
      remedy: {check: open, action: uncordon, with: {node: worker2}}   # Or "none"
    fix:
      command: /kubectl uncordon worker2/
    after: {resolved: true}            # Or "by_hand", for what a person has to do
```

Write down what should happen from what broke, and not from what the app does now. Only the wording of `finding` and `title` is that of the app.

## Files

| | |
|---|---|
| `bin/sim` | All commands |
| `alerts/`, `suites/` | The scenarios |
| `stack/` | The containers they share, and the settings of Prometheus, Loki and Alertmanager |
| `world/` | The simulator. `baseline.py` is a healthy HomeCloud, and `faults.py` is what can break |
| `machine/` | The image of a simulated Pi or VM |
| `verify/` | Walks through Handrail as a person would, and compares |
