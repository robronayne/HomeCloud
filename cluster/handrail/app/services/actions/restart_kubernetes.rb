module Actions
  class RestartKubernetes < Base
    group "Pis"
    title "Restart k3s"
    button "Restart k3s on %{node}"
    about "Restarts the local k3s service and renews eligible certificates."
    careful "Restarting k3s on master briefly interrupts the Kubernetes API."
    param :node, "Pi", -> { Settings.nodes }

    evidence do |values|
      [Checks::Nodes.new, Checks::Resource.new(:node, values[:node], condition: "Ready", label: "Node reports Ready to Kubernetes"),
       Checks::Graph.new(%(count(kube_pod_info{node="#{values[:node]}"})), label: "Pods on the node"),
       Checks::Log.new(%({node="#{values[:node]}", service=~"k3s.*"}), label: "Service log for k3s, last hour", hours: 1, limit: 10)]
    end

    step "Restart k3s" do
      on_machine params[:node], "restart-kubernetes", timeout: 200
    end

    step "Wait until the node is Ready" do
      sleep(5) unless dry
      wait_until("Kubernetes on #{params[:node]} did not come back", timeout: 300) do
        ready = Kubernetes.condition(Kubernetes.get(:node, params[:node]), "Ready")
        note(ready["message"].to_s.truncate(80))
        ready["status"] == "True"
      end
    end
  end
end
