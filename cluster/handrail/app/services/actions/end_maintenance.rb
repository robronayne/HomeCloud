module Actions
  class EndMaintenance < Base
    group "Pis"
    title "End maintenance"
    button "End maintenance on %{machine}"
    about "Resumes notifications for this host."
    param :machine, "Pi", -> { Settings.machines.keys }

    step "Delete the maintenance window" do
      kubectl "delete", "maintenancewindow", "handrail-#{params[:machine]}", "--ignore-not-found", timeout: 90
    end
  end
end
