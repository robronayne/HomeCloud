module Actions
  class UpdateVm < Base
    group "Backups and updates"
    title "Update the VM services"
    about "Runs the nightly deployment from main immediately."
    careful "Containers with a new version restart."

    evidence do |_|
      [Checks::Machine.new("vm", "logs update", label: "Last lines of the update log", limit: 15, fresh: 10),
       Checks::Graph.new(%(sum(rate(node_cpu_seconds_total{instance=~"vm:.*", mode!="idle"}[2m]))), label: "CPU cores in use", unit: " cores", digits: 1)]
    end

    step "Start the update service" do
      on_machine "vm", "update"
    end

    step "Wait for it to finish" do
      answer = wait_until("the update did not finish", timeout: 3600, every: 5) do
        state = on_machine("vm", "update-state", quiet: true, timeout: 20).strip
        state unless state == "running"
      end
      stop!("The VM update failed. Review the journal.") unless dry || answer == "ok"
    end
  end
end
