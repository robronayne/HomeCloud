module Actions
  class SyncSecret < Base
    group "Keys"
    title "Sync a secret"
    button "Sync %{secret}"
    about "Copies the current value from Vaultwarden."
    settles_at_once
    param :secret, "Secret", -> { SyncSecret.names }

    def self.names = Kubernetes.list(:externalsecret).map { |secret| secret["metadata"].values_at("namespace", "name").join("/") }.sort

    step "Force a sync" do
      sync_secret(params[:secret])
      conclude "The ExternalSecret refreshed successfully. Check dependent workloads for any required restart."
    end
  end
end
