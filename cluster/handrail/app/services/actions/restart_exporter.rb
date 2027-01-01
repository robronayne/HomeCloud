module Actions
  class RestartExporter < Base
    group "Pis"
    title "Restart node_exporter"
    button "Restart node_exporter on %{machine}"
    about "Briefly interrupts host metrics collection."
    param :machine, "Pi", -> { Settings.machines.keys }

    evidence do |values|
      [Checks::Graph.new(%(up{job="raspberry-pi-nodes", instance=~"#{values[:machine]}:.*"}), label: "Prometheus scrape · 1 is up")]
    end

    step("Restart node_exporter") { on_machine params[:machine], "restart-exporter" }

    step "Wait for the next successful scrape" do
      up = %(up{job="raspberry-pi-nodes", instance=~"#{params[:machine]}:.*"})
      after = Time.current.to_i
      wait_until("Prometheus has not completed a successful scrape of #{params[:machine]} since the restart.", timeout: 180, every: 5) do
        # One from before the restart proves nothing
        Prometheus.query("#{up} == 1 and timestamp(#{up}) > #{after}").any?
      end
    end
  end
end
