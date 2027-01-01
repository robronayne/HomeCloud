module Actions
  class TestRestore < Base
    group "Backups and updates"
    title "Run a restore test"
    button "Run the %{test} restore test"
    about "Restores the latest backup into an empty database on the VM."
    param :test, "Which", -> { Settings[:vm][:restoreTests] }
    evidence { |_| [Checks::Reading.new("homecloud_restore_test_rows", label: "Rows restored")] }

    step("Start the test") { on_machine "vm", "restore-test #{params[:test]}" }

    step "Wait for it to finish" do
      answer = wait_until("the test did not finish", timeout: 3600, every: 5) do
        state = on_machine("vm", "restore-test-state #{params[:test]}", quiet: true, timeout: 20).strip
        state unless state == "running"
      end
      on_machine "vm", "restore-test-logs #{params[:test]}"
      stop!("The restore test failed. Review the restore log.") unless dry || answer == "ok"
      conclude "The restore test completed successfully."
    end
  end
end
