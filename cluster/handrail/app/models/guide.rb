# What no button can do, such as replacing a card, is written down in the repository. It is on GitHub, so
# it can also be read while the cluster is down
Guide = Data.define(:title, :path) do
  def self.find(key) = Guide::ALL[key]
  def url = Settings.github(path)
end
Guide::ALL = {
  disk: Guide.new("A disk that fails", "cluster/ansible/roles/disk_health/README.md"),
  replace_card: Guide.new("Replacing a microSD card or the SSD", "cluster/boot/replace-card.md"),
  restore_passwords: Guide.new("Getting the passwords back", "cluster/helm/vaultwarden/restore.md"),
  kubernetes_certificate: Guide.new("Renewing the Kubernetes certificates", "cluster/ansible/kubernetes-certificates.md"),
  patching: Guide.new("Monthly patching", "cluster/helm/patching/monthly-patching.md#when-it-fails"),
  vpn_key: Guide.new("Replacing the ProtonVPN key of the cluster", "cluster/helm/gluetun/vpn-keys.md#cluster"),
  vpn_key_vm: Guide.new("Replacing the ProtonVPN key of the VM", "cluster/helm/gluetun/vpn-keys.md#vm"),
  aws_keys: Guide.new("Replacing the AWS keys", "backups/aws-keys.md"),
  manual_updates: Guide.new("Updating what nothing updates", "cluster/flux/manual-updates.md"),
  restore_drill: Guide.new("Restore drill", "backups/restore-drill.md"),
  tailscale: Guide.new("Tailscale sign-ins and keys", "tailscale/sign-ins-and-keys.md")
}.freeze
