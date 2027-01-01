module Actions
  class PatchVm < Base
    group "Backups and updates"
    title "Patch the VM"
    about "Updates Ubuntu and Docker."
    careful "A Docker update restarts all containers."

    evidence do |_|
      [Checks::Machine.new("vm", "logs patch", label: "Last lines of the patch log", limit: 15, fresh: 10),
       Checks::Graph.new(%(sum(rate(node_cpu_seconds_total{instance=~"vm:.*", mode!="idle"}[2m]))), label: "CPU cores in use", unit: " cores", digits: 1)]
    end

    step "Start the patch service" do
      on_machine "vm", "patch"
    end

    step "Wait for it to finish" do
      answer = wait_until("the patching did not finish", timeout: 7200, every: 10) do
        state = on_machine("vm", "patch-state", quiet: true, timeout: 20).strip
        state unless state == "running"
      end
      stop!("The VM patch failed. Review the journal.") unless dry || answer == "ok"
    end
  end
end
