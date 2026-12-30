# Falco Helm Chart

[Falco](https://falco.org/) watches what every program on the Pis does, and warns about signs of a break-in. It only watches, and never stops anything.

This chart is the official one with our settings, our own rules, and the kernel module that Falco needs.

```
every program ──► kernel module ──► Falco on each Pi ─┬─► Fluent Bit ──► Loki ──► Grafana, Network - Security
                                                      └─► Prometheus ──► ntfy ──► your phone
```

## What It Watches For

The [official stable rules](https://falcosecurity.github.io/rules/overview/), such as reading password files, or running a program that is not part of the image. And ours:

| Rule | Priority |
|---|---|
| Crypto Miner | Critical |
| Cluster Keys Read | Warning |
| Login or Startup Files Changed on a Pi | Warning |
| Software Installed in a Container | Warning |
| Kubernetes Token Read by a Shell | Warning |

**Warning** and worse is sent to your phone. **Notice**, such as opening a shell in a container, is only in the logs.

## When You Get an Alert

Open the **Network - Security** dashboard in Grafana. **What Falco Saw** has the program, the container and the Pi.

**Some alerts are you.** Running an Ansible playbook changes startup files, and so does installing something on a Pi. If the time matches, ignore it. To not get it at all, open a [`MaintenanceWindow`](../homecloud-operator/README.md#maintenancewindow) first.

If a service sets off a rule every day, add an exception to `customRules` in [`values.yaml`](./values.yaml), as the first entry there does. Do not turn off the whole rule.

## The Kernel Module

Falco normally uses eBPF, which needs a kernel with BTF. [Raspberry Pi kernels do not have it](https://github.com/raspberrypi/linux/issues/6622), and Falco has no ready-made module for them.

So [`files/load-driver.sh`](./files/load-driver.sh) builds the module on each Pi before Falco starts, with the compiler and kernel headers that Raspberry Pi OS already has. It takes about a minute, and again after each kernel update. The result is kept in `/var/lib/homecloud-falco` on the Pi.

**If a Pi restarts 3 times within an hour** after loading the module, the module is left out until the hour is over. A bad module can not keep a Pi in a restart loop.

## Installation

Flux installs it. On a cluster without Flux, run these from `cluster/`:

```bash
helm dependency build ./helm/falco
helm upgrade --install falco ./helm/falco -n falco --create-namespace
```

## Updating

Falco and its module have to match, so Flux does not update them. To do it by hand:

1. Change the version under `dependencies` in [`Chart.yaml`](./Chart.yaml), and run `helm dependency update ./helm/falco`
2. Set the new Falco version, the chart's `appVersion`, in both places in [`values.yaml`](./values.yaml)
3. Get the source of the module that goes with it, on a computer with Docker. This prints the driver version:

   ```bash
   docker run --rm --entrypoint sh falcosecurity/falco-driver-loader:<falco version> \
     -c 'cd /usr/src && tar cz falco-*' > helm/falco/files/driver.tgz
   tar tzf helm/falco/files/driver.tgz | head -1
   ```

4. Put that driver version in `command` of `load-driver` in `values.yaml`
5. Commit it all, including `Chart.lock`

## Removing It

Pause it in Flux and run `helm uninstall falco -n falco`. Then, on each Pi:

```bash
sudo rmmod falco && sudo rm -r /var/lib/homecloud-falco
```

## Troubleshooting

```bash
kubectl get pods -n falco -o wide
kubectl logs -n falco <pod> -c load-driver
kubectl logs -n falco <pod> -c falco
```

- **`The headers of kernel ... are missing`**: run `sudo apt install linux-headers-rpi-v8` on that Pi
- **`The driver could not be built`**: the new kernel is too new for this Falco. Update Falco. Everything else keeps working
- **Events Falco Missed** is high: that Pi is too busy. Move something off it
