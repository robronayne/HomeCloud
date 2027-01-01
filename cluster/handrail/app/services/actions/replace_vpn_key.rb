module Actions
  class ReplaceVpnKey < Base
    group "Keys"
    title "Replace a ProtonVPN key"
    about "Paste only the PrivateKey value from Proton."
    param :item, "Which one", -> { Vault.choices("wireguard") }
    param :key, "New key", /\A[A-Za-z0-9+\/]{43}=\z/, secret: true, hint: "The PrivateKey from Proton: 44 characters that end with ="
    include KeySteps

    evidence do |values|
      if Vault.items.dig(values[:item], :credential)
        [Checks::Rollout.new("vpn/gluetun", label: "Gluetun deployment"),
         Checks::Log.new(%({service="gluetun", namespace="vpn"}), label: "Gluetun log, last hour", hours: 1, limit: 12)]
      else
        [Checks::Log.new(%({node="vm", service="gluetun"}), label: "Gluetun log on the VM, last hour", hours: 1, limit: 12)]
      end
    end

    def new_value = { password: secret(:key) }

    def see_that_it_works
      return works_on_the_vm unless item[:credential]

      namespace, name = item[:credential].split("/")
      result = wait_until("the VPN did not start with it", timeout: 900, every: 5) do
        status = Kubernetes.get(:expiringcredential, name, namespace:)["status"] || {}
        note("Checked: #{status['verified'] || 'not yet'}")
        status["verified"] if status["verifiedAt"].present? && Time.zone.parse(status["verifiedAt"]) >= @command.started_at
      end
      stop!("VPN verification failed. Check the replacement key in Proton VPN before retiring the old key.") unless result == "Passed"
      conclude "VPN verification passed. Identify the old key by creation date before revoking it in Proton VPN."
    end

    def works_on_the_vm
      wait_until("the downloads have no connection through the VPN", timeout: 240, every: 10) do
        answer = on_machine("vm", "vpn-address", quiet: true, timeout: 60)
        downloads, home = %w[downloads home].map { |name| answer[/^#{name} (\S+)/, 1] }
        downloads && home && downloads != home
      end
      conclude "The download client and VM report different public IP addresses. Verify the VPN exit address before revoking the old key."
    end
  end
end
