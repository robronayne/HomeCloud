module Actions
  class DeployNow < Base
    evidence { |_| [Checks::Every.new(:helmrelease, label: "Helm release readiness"), Checks::Pods.new(label: "Pod readiness")] }
    group "Services"
    title "Sync Flux now"
    about "Deploys main without waiting for the next sync."

    step "Request a sync" do
      @asked = Time.now.utc.iso8601
      kubectl "annotate", "gitrepository", "flux-system", "-n", "flux-system", "reconcile.fluxcd.io/requestedAt=#{@asked}", "--overwrite"
    end

    step "Wait for the sync" do
      repository = wait_until("Flux did not look", timeout: 120) do
        found = Kubernetes.get(:gitrepository, "flux-system", namespace: "flux-system")
        found if found.dig("status", "lastHandledReconcileAt") == @asked
      end
      next if dry

      ready = Kubernetes.condition(repository, "Ready")
      stop!(ready["message"]) unless ready["status"] == "True"
      say ready["message"]
    end
  end
end
