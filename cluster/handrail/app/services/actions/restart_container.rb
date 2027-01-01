module Actions
  class RestartContainer < Base
    group "Services"
    title "Restart a container"
    button "Restart %{container}"
    about "The service may be unavailable during the restart."
    param :container, "Service", -> { Settings[:vm][:containers] }

    evidence do |values|
      [Checks::Graph.new(%(sum(container_memory_working_set_bytes{name="#{values[:container]}"}) / 1048576), label: "Memory in use", unit: " MB"),
       Checks::Machine.new("vm", "container-logs #{values[:container]}", label: "Last lines of the container log", limit: 12, fresh: 10)]
    end

    step "Restart the container" do
      on_machine "vm", "restart-container #{params[:container]}", timeout: 200
    end

    step "Wait until it is running" do
      wait_until("#{params[:container]} did not come back", timeout: 240) do
        state = on_machine("vm", "container-state #{params[:container]}", quiet: true, timeout: 20).strip
        note(state)
        %w[running healthy].include?(state)
      end
    end
  end
end
