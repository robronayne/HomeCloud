module Actions
  class RepairFiles < Base
    group "Disks"
    title "Repair damaged files"
    button "Repair damaged files on %{machine}"
    about "Reinstalls packages with damaged files and removes unused container images."
    settles_at_once
    param :machine, "Pi", -> { Settings.machines.keys }
    evidence { |values| [Checks::Machine.new(values[:machine], "damaged-files", label: "Files that the last scan reported", empty: "Nothing")] }

    step("Reinstall the packages") { on_machine params[:machine], "repair-packages", timeout: 900 }

    step "Run crictl rmi --prune" do
      next note("This Pi runs no containers") unless Settings.nodes.include?(params[:machine])

      on_machine params[:machine], "clean-images", timeout: 300
    end

    step "Suggest a new scan" do
      conclude "Run the file scan again to verify the repair. The scan can take up to an hour.", fix(:check_disk, machine: params[:machine], kind: "files")
    end
  end
end
