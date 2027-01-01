module Responses
  class KeyRotation < Base
    title "Credential rotation or verification alert"
    alerts "Expiring", "ExpiryUnknown", "CredentialNotWorking"
    about "Review the expiration date, vault sync and verification result."

    def item
      return "protonvpn-wireguard-cluster" if name == "protonvpn" && namespace == "vpn"
      return "protonvpn-wireguard-vm" if name == "protonvpn-vm"

      Vault.items.find { |_, entry| Array(entry[:secrets]).include?("#{namespace}/#{name}") }&.first
    end

    # Chores are in the same list as the keys, without an item in Vaultwarden
    GUIDES = { "protonvpn" => :vpn_key, "protonvpn-vm" => :vpn_key_vm, "kubernetes-certificate" => :kubernetes_certificate,
               "tailscale-sign-in" => :tailscale, "manual-updates" => :manual_updates, "restore-drill" => :restore_drill }.freeze
    CHORES = %w[kubernetes-certificate tailscale-sign-in manual-updates restore-drill].freeze
    def steps = GUIDES[name]
    def chore? = CHORES.include?(name)

    def kind = Vault.items.dig(item, :kind)
    def secret = ("#{namespace}/#{name}" if Array(Vault.items.dig(item, :secrets)).include?("#{namespace}/#{name}"))

    check(:trend) { Checks::Graph.new(%((homecloud_credential_expires_timestamp_seconds{name="#{name}"} - time()) / 86400), label: "Credential lifetime remaining", unit: " days", hours: 168, digits: 1) }
    check(:expires) { Checks::Metric.new(%(homecloud_credential_remind_timestamp_seconds{name="#{name}"} > bool time()), label: "Credential rotation", pass: "The scheduled rotation reminder for #{name} is still in the future.", otherwise: "Due", wrong: :bad) }
    check(:works) { Checks::Resource.new(:expiringcredential, name, namespace:, is: { verified: "Passed" }, label: "Credential verification") if name == "protonvpn" }
    check(:known) { Checks::Resource.new(:expiringcredential, name, namespace:, condition: "ExpiryKnown", label: "Credential expiry metadata") }
    check(:vault) { Checks::Rollout.new("vault/cluster-secrets", label: "Vault sync deployment") }
    check(:address) { Checks::Machine.new("vm", "vpn-address", label: "Public IP of qBittorrent, and of the VM itself", fresh: 120) if name == "protonvpn-vm" }

    cause(:vault, try: %i[restart_service sync_secret]) { "The cluster-secrets deployment is unavailable. Restore vault synchronization before rotating the credential." if bad?(:vault) }
    cause(:known, try: %i[sync_secret]) { "The expiry date is missing. Check the vault item and refresh its metadata." if bad?(:known) }
    cause(:works, try: %i[replace_vpn_key]) { "The operator could not verify the VPN credential. Verify any replacement before retiring the old key." if bad?(:works) && ok?(:vault) }
    cause(:expires, guide: :steps) { "This chore is due. Follow its steps, then set the next date in the cluster-secrets values." if chore? && bad?(:expires) }
    cause(:expires, guide: :steps, try: %i[replace_vpn_key new_password new_tailscale_key]) { "Credential rotation is due for #{name}." if bad?(:expires) && ok?(:vault) && ok?(:known) }
    cause(:expires) { "The current credential is outside its rotation window." if ok?(:expires) }

    option(:replace_vpn_key, item: :item) { kind == "wireguard" }
    option(:new_password, item: :item) { kind == "password" }
    option(:new_tailscale_key, item: :item) { kind == "tailscale" }
    option(:sync_secret, secret: :secret) { secret }
    option :restart_service, service: "vault/cluster-secrets"

    def links
      case kind
      when "wireguard" then { "Open Proton VPN" => RotationGuide::PROTON }
      when "tailscale" then { "Open Tailscale keys" => "https://login.tailscale.com/admin/settings/keys" }
      else {}
      end
    end
  end
end
