# Kyverno Policies Helm Chart

The rules that [Kyverno](../kyverno/README.md#the-rules) checks. Which ones there are, and what to do when one refuses something, is in its README.

It is a chart of its own because Kyverno has to be running before Kubernetes accepts the rules.

## Values

| Value | Purpose |
|---|---|
| `systemNamespaces` | Where no rule applies |
| `policies.<rule>.action` | `Deny` refuses, `Audit` only reports |
| `policies.<rule>.exceptNamespaces` | Where this rule does not apply |
| `policies.<rule>.allowed` | Folders, capabilities or registries that are fine |
