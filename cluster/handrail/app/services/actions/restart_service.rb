module Actions
  class RestartService < Base
    group "Services"
    title "Restart a deployment"
    button "Restart %{service}"
    about "The service may be unavailable during the restart."
    param :service, "Service", -> { Settings[:restart].flat_map { |namespace, names| names.map { |name| "#{namespace}/#{name}" } }.sort }

    evidence do |values|
      namespace, name = values[:service].split("/")
      [Checks::Rollout.new(values[:service], label: "Deployment is available"),
       Checks::Graph.new(%(sum(container_memory_working_set_bytes{namespace="#{namespace}", pod=~"#{name}-.*", name!=""}) / 1048576), label: "Memory in use", unit: " MB"),
       Checks::Log.new(%({namespace="#{namespace}", service=~"#{name}|#{name.delete_prefix('networking-')}"}), label: "Log of the deployment, last hour", hours: 1, limit: 10)]
    end

    step "Restart the deployment" do
      namespace, name = params[:service].split("/")
      # A restart of nothing would look as if it had worked
      stop!("The deployment is scaled to zero replicas. A rollout restart would have no effect.") if !dry && stopped?(namespace, name)
      note("The Tailscale connection may drop during the rollout.") if name == "networking-tailscale"
      kubectl "rollout", "restart", "deployment/#{name}", "-n", namespace
    end

    step "Wait for the rollout" do
      namespace, name = params[:service].split("/")
      kubectl "rollout", "status", "deployment/#{name}", "-n", namespace, "--timeout=5m", timeout: 320
    end

    private

    # kubectl says it better when Kubernetes does not answer
    def stopped?(namespace, name)
      Kubernetes.get(:deployment, name, namespace:).dig("spec", "replicas") == 0
    rescue Unavailable
      false
    end
  end
end
