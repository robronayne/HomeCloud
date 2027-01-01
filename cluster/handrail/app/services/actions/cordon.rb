module Actions
  class Cordon < Base
    group "Pis"
    title "Cordon a node"
    button "Cordon %{node}"
    about "Disables new pod scheduling on this node. Existing pods keep running."
    settles_at_once
    param :node, "Pi", -> { Settings.nodes }

    evidence { |values| [Checks::Nodes.new, Checks::Schedulable.new(values[:node])] }

    step "Cordon the node" do
      kubectl "cordon", params[:node]
    end
  end
end
