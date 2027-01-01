module Actions
  class RemoveDevice < Base
    include Tailnet
    title "Remove the device from Tailscale"
    about "The device must authenticate again to rejoin the tailnet."
    careful "Other devices owned by this user retain access."

    step("Remove the device") { Tailscale.remove(@device) unless dry }

    step "Check that it is gone" do
      wait_until("it is still in the list", timeout: 60) { Tailscale.device(params[:address]).nil? }
      conclude "The device no longer appears in the tailnet."
    end
  end
end
