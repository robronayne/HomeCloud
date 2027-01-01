module Actions
  class StartMaintenance < Base
    group "Pis"
    title "Start maintenance"
    button "Start maintenance on %{machine}"
    about "Silences host alerts and pauses scrapers and updates during maintenance."
    param :machine, "Pi", -> { Settings.machines.keys }
    param :duration, "For", -> { [["1 hour", "1h"], ["2 hours", "2h"], ["4 hours", "4h"]] }

    def self.manifest(machine, duration, reason)
      { apiVersion: "homecloud.internal/v1alpha1", kind: "MaintenanceWindow", metadata: { name: "handrail-#{machine}" },
        spec: { machines: [machine], duration:, reason: } }.to_json
    end

    step "Create the maintenance window" do
      kubectl "delete", "maintenancewindow", "handrail-#{params[:machine]}", "--ignore-not-found"
      kubectl "create", "-f", "-", stdin: StartMaintenance.manifest(params[:machine], params[:duration], "From Handrail")
    end
  end
end
