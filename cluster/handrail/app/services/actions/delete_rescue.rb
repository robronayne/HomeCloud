module Actions
  class DeleteRescue < Base
    group "Disks"
    title "Delete rescue archives"
    about "Deletes all rescue archives from the SSD."
    careful "This cannot be undone."

    step("List the copies") { on_machine "master", "rescue-list" }
    step("Delete the copies") { on_machine "master", "rescue-delete" }
  end
end
