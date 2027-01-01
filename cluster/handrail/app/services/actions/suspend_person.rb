module Actions
  class SuspendPerson < Base
    include Tailnet
    title "Suspend the Tailscale user"
    about "All of their devices lose access until you restore them."
    careful "Affects every device they own."

    step "Suspend the user" do
      next if dry

      user = Tailscale.owner_of(@device) || stop!("They are not a member of your tailnet, so ban the device instead")
      stop!("That is you, the owner of the tailnet. If it was not you, change the password of the account you sign in to Tailscale with") if user["role"] == "owner"
      Tailscale.suspend(user)
      conclude "Suspended Tailscale user #{user['loginName']}.", fix(:restore_person)
    end
  end
end
