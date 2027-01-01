module Actions
  class SignOutDevice < Base
    include Tailnet
    title "Sign the device out of Tailscale"
    about "Requires a new sign-in to restore tailnet access."
    careful "The device loses access within seconds."

    step "Sign out the device" do
      Tailscale.expire(@device) unless dry
      conclude "The device must authenticate again to access the tailnet."
    end
  end
end
