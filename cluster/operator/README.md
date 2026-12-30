# HomeCloud Operator

The code behind the [homecloud-operator chart](../helm/homecloud-operator/README.md). That README explains what it does. This one is about changing it.

| Folder | Contents |
|---|---|
| `api/v1alpha1/` | The five kinds. The CRDs are generated from these |
| `internal/controller/` | One controller for each kind. `house_controller.go` does what all `HomeService`s share: names, checks, and the home page |
| `internal/kuma/` | Talks to Uptime Kuma, which has no API, the way its web page does |
| `internal/notify/` | Alertmanager and ntfy |
| `internal/volumes/` | The agent on each Pi that measures volumes |
| `internal/probe/` | What the VPN test pods run |

One program does all three jobs: `operator manager`, `operator agent`, and `operator probe`.

## Making a Change

1. Change the code. After a change in `api/`, run `make generate`, which writes the CRDs into the chart
2. Run `make test`
3. Raise `appVersion` and `version` in the chart's [`Chart.yaml`](../helm/homecloud-operator/Chart.yaml). That is the tag of the image, and one that exists is never replaced
4. Merge to `main`. GitHub builds the image, and Flux installs it. Flux may be faster than the build, and then tries again every 2 minutes

It was made with [Kubebuilder](https://book.kubebuilder.io/), so `kubebuilder create api` adds another kind. Only the parts in use were kept.

## Rules to Keep

- **No condition named `Ready`** and no `observedGeneration` directly under `status`. Flux waits for those, and a service that is down would then block its own chart
- **Read state that must not repeat with `Direct`**, not from memory. That copy can be a moment old, and you would get the same message twice
- **Never take over or delete what someone else made.** `ensure` and `remove` check the owner
- **Not knowing is not a result.** An unmeasured volume stops nothing, and a test without internet is not `Safe`
