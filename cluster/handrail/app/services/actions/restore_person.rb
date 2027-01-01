module Actions
  class RestorePerson < Base
    group "Tailscale"
    title "Restore a suspended Tailscale user"
    about "Restores tailnet access for this user’s devices."
    param :person, "Who", -> { Tailscale.users.select { |user| user["status"] == "suspended" }.map { |user| [user["loginName"], user["id"]] } }

    step "Restore the user" do
      Tailscale.restore(params[:person]) unless dry
      conclude "Tailnet access has been restored for this user."
    end
  end
end
