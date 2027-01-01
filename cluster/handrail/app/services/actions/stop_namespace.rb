module Actions
  class StopNamespace < Base
    group "Keys and VPN"
    title "Stop deployments"
    button "Stop deployments in %{namespace}"
    about "Scales eligible deployments to zero replicas. StatefulSets, DaemonSets and jobs keep running."
    careful "These deployments require a separate restart."
    settles_at_once
    param :namespace, "Namespace", -> { Settings[:stop].keys.map(&:to_s) }

    evidence do |values|
      [Checks::Stoppable.new(values[:namespace], label: "Deployments that would be scaled to 0"),
       Checks::Graph.new(%(sum(rate(container_network_transmit_bytes_total{namespace="#{values[:namespace]}"}[2m])) / 1024), label: "Network traffic sent by the namespace", unit: " KB/s", digits: 1)]
    end

    # Handrail cannot start anything again once it has stopped itself
    def self.deployments(namespace, all = Kubernetes.list(:deployment, namespace:))
      only = Array(Settings[:stop][namespace.to_sym])
      all.select do |deployment|
        name = deployment.dig("metadata", "name")
        name != "handrail" && (only.empty? || only.include?(name))
      end
    end

    step "Scale the deployments to 0" do
      @stopped = StopNamespace.deployments(params[:namespace]).reject { |deployment| deployment.dig("spec", "replicas") == 0 }
      stop!("No eligible deployments request more than zero replicas.") if @stopped.empty?

      @stopped.each do |deployment|
        name, uid = deployment["metadata"].values_at("name", "uid")
        # Before it happens, so that it is known even if the answer gets lost
        @command.remember(name, "replicas" => deployment.dig("spec", "replicas") || 1, "uid" => uid, "at" => Time.current.utc.iso8601)
        kubectl "scale", "deployment", name, "-n", params[:namespace], "--replicas=0"
      end
    end

    # A pod that is ending can still send, and the deployment no longer counts it
    step "Wait until their pods are gone" do
      wait_until("Some pods did not stop", timeout: 180) do
        left = @stopped.sum do |deployment|
          labels = deployment.dig("spec", "selector", "matchLabels").to_h.map { |pair| pair.join("=") }.join(",")
          next 0 if labels.empty?

          Kubernetes.list(:pod, namespace: params[:namespace], labels:).count { |pod| %w[Succeeded Failed].exclude?(pod.dig("status", "phase")) }
        end
        note("#{left} still there")
        left.zero?
      end
      conclude "Scaled #{@stopped.map { |deployment| deployment.dig('metadata', 'name') }.join(', ')} to zero replicas. Other workloads may still run. Repeat the VPN leak test."
    end
  end
end
