module Actions
  class SyncSecrets < Base
    group "Keys and VPN"
    title "Sync all secrets"
    about "Copies the current values from Vaultwarden."

    step "Force a sync of each" do
      @started = Time.now.utc
      SyncSecret.names.each do |secret|
        namespace, name = secret.split("/")
        kubectl "annotate", "externalsecret", name, "-n", namespace, "force-sync=#{@started.to_i}", "--overwrite"
      end
    end

    step "Wait until all are synced" do
      wait_until("Some secrets did not arrive", timeout: 300) do
        secrets = Kubernetes.list(:externalsecret)
        missing = secrets.reject { |secret| Kubernetes.true?(secret, "Ready") && Time.iso8601(secret.dig("status", "refreshTime")) >= @started.floor }
        note("#{secrets.size - missing.size} of #{secrets.size} are here")
        missing.empty?
      end
    end
  end
end
