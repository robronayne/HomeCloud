# Tailscale Settings

Who can reach what on the tailnet, where names are looked up, and how long a device stays signed in. Change them here and not in the admin console, or the next `terraform apply` undoes it.

| File | What is in it |
|---|---|
| [`policy.hujson`](./policy.hujson) | Who can reach what, over the network and SSH |
| [`main.tf`](./main.tf) | Names, sign-ins, and the policy above |
| `terraform.tfvars` | Your Tailscale login. Git ignores it |

## Who Can Reach What

| | The Pis, the Kubernetes API, PostgreSQL | Pages of the services | Everything on the VM |
|---|---|---|---|
| Your own devices | Yes | Yes | Yes |
| The cluster's Tailscale pod, and the VM (`tag:homecloud`) | No | Yes | Yes |
| Anybody else who joins the tailnet, or who you share a device with | No | Yes | No |

So someone who breaks into a service on the VM does not get to the SSH of the Pis through Tailscale. Most pages still ask for a password of their own.

**You cannot lock yourself out by mistake.** The policy ends with tests, such as "the owner reaches the SSH of the master". Tailscale runs them first, and refuses a policy that fails one.

## Changing Something

You need an access token. In [Settings → Keys](https://login.tailscale.com/admin/settings/keys), choose **Generate access token**, with an expiration of 1 day. It can change everything on the tailnet, so do not save it. The prompt keeps it out of your shell history:

```bash
cd tailscale
printf "Access token: "; read -rs TAILSCALE_API_KEY; echo; export TAILSCALE_API_KEY
terraform init
terraform plan
terraform apply
unset TAILSCALE_API_KEY
```

Read what `plan` prints before you say yes to `apply`. Lines with `-` are what the tailnet loses.

## The First Time

1. Copy `terraform.tfvars.example` to `terraform.tfvars`, and enter your login. The [Users](https://login.tailscale.com/admin/users) page shows it. For some accounts it is not an email address, such as `name@github`
2. Save a copy of what you have now. Copy the text on [Access controls](https://login.tailscale.com/admin/acls) to a file outside this repository
3. Run the commands above, up to `terraform plan`. The first plan takes over the settings that exist, and shows how they differ from the files here
4. **Look for anything that you want to keep**, such as a rule for another device, and add it to `policy.hujson` first. Everything that is not in it is removed
5. Run `terraform apply`. Then check that these still work, from a phone hotspot:

   ```bash
   curl -I https://grafana.homecloud.internal
   ssh pi@master.homecloud.internal hostname
   ssh homecloud@vm hostname
   kubectl get nodes
   ```

If something stopped, paste the copy from step 2 back on the Access controls page. The page always works, whatever the policy says.

If `plan` says that `homecloud.internal` cannot be imported, the tailnet has no such name yet. Remove the `import` block for `tailscale_dns_split_nameservers` on your computer, and Terraform creates it.

## Good to Know

- **Some things stay in the console**: removing a device, turning off its key expiry, and auth keys. They are about one device and not the tailnet, see [Sign-Ins and Keys](../runbooks/tailscale.md)
- **What Terraform remembers** is in `terraform.tfstate`, on your computer only. If you lose it, nothing is lost: the `import` blocks read everything again
- **The addresses** in `policy.hujson` are the same as in the [networking chart](../cluster/helm/networking/values.yaml). Change both
