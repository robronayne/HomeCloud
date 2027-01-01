module Actions
  class Uncordon < Base
    group "Pis"
    title "Uncordon a node"
    button "Uncordon %{node}"
    about "Enables Kubernetes scheduling on this node."
    settles_at_once
    param :node, "Pi", -> { Settings.nodes }

    evidence do |values|
      [Checks::Nodes.new, Checks::Schedulable.new(values[:node]),
       Checks::Graph.new(%(kube_node_spec_unschedulable{node="#{values[:node]}"}), label: "Scheduling status · 1 = cordoned"),
       Checks::Graph.new(%(count(kube_pod_info{node="#{values[:node]}"})), label: "Pods on the node", hours: 3)]
    end

    step "Check that the node is Ready" do
      stop!("Node #{params[:node]} is not Ready. Scheduling remains disabled.") unless dry || Kubernetes.true?(Kubernetes.get(:node, params[:node]), "Ready")
    end

    step "Uncordon the node" do
      kubectl "uncordon", params[:node]
    end
  end
end
