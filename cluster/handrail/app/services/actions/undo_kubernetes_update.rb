module Actions
  class UndoKubernetesUpdate < Base
    group "Backups and updates"
    title "Roll back k3s"
    button "Roll back k3s on %{node}"
    about "Restores the previous k3s binary on a worker and restarts the agent."
    careful "The next patch run may reinstall the newer version."
    param :node, "Pi", -> { Settings.nodes - ["master"] }
    evidence { |values| [Checks::Resource.new(:node, values[:node], condition: "Ready", label: "Node reports Ready to Kubernetes")] }

    step("Install the previous version") { on_machine params[:node], "undo-k3s", timeout: 200 }

    step "Wait until the node is Ready" do
      sleep(5) unless dry
      wait_until("Kubernetes did not come back", timeout: 300) { Kubernetes.true?(Kubernetes.get(:node, params[:node]), "Ready") }
      conclude "Kubernetes reports that #{params[:node]} is Ready."
    end
  end
end
