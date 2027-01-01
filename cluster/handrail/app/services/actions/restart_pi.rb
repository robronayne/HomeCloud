module Actions
  class RestartPi < Base
    group "Pis"
    title "Reboot a Pi"
    button "Reboot %{machine}"
    about "Temporarily silences host alerts and reboots the Pi."
    careful "Services on this Pi are unavailable during the reboot."
    param :machine, "Pi", -> { Settings.machines.keys }

    evidence do |values|
      [Checks::Graph.new(%(up{job="raspberry-pi-nodes", instance=~"#{values[:machine]}:.*"}), label: "Prometheus scrape · 1 is up"),
       Checks::Graph.new(%((time() - node_boot_time_seconds{instance=~"#{values[:machine]}:.*"}) / 60), label: "Uptime", unit: " min"),
       Checks::Log.new(%({node="#{values[:machine]}", service=~"kernel|k3s.*"}), label: "Kernel and k3s log, last hour", hours: 1, limit: 8)]
    end

    # While it runs, its data can still be copied. It may not start again
    DISK_ALERTS = %w[DiskReadOnly DiskTestFailed DiskUnhealthy DiskErrorLogged].freeze

    # A drive that is not there gives the same errors, and a restart is what brings it back
    def self.failing_disk(alerts)
      gone = alerts.select { |alert| alert.name == "DiskMissing" }.map { |alert| alert.labels["mount"] }
      alerts.find do |alert|
        DISK_ALERTS.include?(alert.name) && !(gone.any? && alert.name == "DiskErrorLogged") &&
          gone.exclude?(alert.labels["mount"] || alert.labels["mountpoint"])
      end
    end

    step "Check for open disk alerts" do
      next if dry

      failing = RestartPi.failing_disk(Alertmanager.alerts(with_closed: true).select { |alert| alert.machine == params[:machine] })
      stop!("Reboot blocked by a disk alert. Copy the data first. #{failing.headline}.") if failing
    rescue Unavailable => error
      say "#{error.message}, so this was not checked"
    end

    step("Silence its alerts") { quiet(params[:machine], "20m", "Restarting from Handrail") }

    step "Reboot" do
      @before = on_machine(params[:machine], "boot-id", quiet: true).strip
      note("Handrail runs on this Pi and will disconnect during the reboot.") if ENV["NODE_NAME"] == params[:machine]
      on_machine params[:machine], "restart"
    end

    step "Wait for a new boot ID" do
      wait_until("#{params[:machine]} did not come back. Look at its lights and its screen", timeout: 900, every: 5) do
        now = on_machine(params[:machine], "boot-id", quiet: true, timeout: 20).strip
        now.present? && now != @before
      end
    end

    step "Wait until the node is Ready" do
      next note("This Pi is outside the Kubernetes cluster.") unless Settings.nodes.include?(params[:machine])

      wait_until("Kubernetes on #{params[:machine]} did not come back", timeout: 600, every: 5) do
        Kubernetes.true?(Kubernetes.get(:node, params[:machine]), "Ready")
      end
    end
  end
end
