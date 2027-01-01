module Actions
  class PowerOffPi < Base
    group "Pis"
    title "Shut down a Pi"
    button "Shut down %{machine}"
    about "Shuts down the host before card removal."
    careful "Restoring power requires physical access."
    param :machine, "Pi", -> { Settings.machines.keys }

    step("Silence its alerts") { quiet(params[:machine], "4h", "Turned off from Handrail") }
    step("Shut it down") { on_machine params[:machine], "power-off" }

    step "Wait until it stops answering" do
      wait_until("it still answers", timeout: 180, every: 5) { !answers?(params[:machine]) }
      sleep(10) unless dry # It stops answering a moment before it has written everything
      conclude "The Pi stopped responding to SSH. Verify shutdown before removing the card."
    end
  end
end
