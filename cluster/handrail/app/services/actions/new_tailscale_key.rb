module Actions
  class NewTailscaleKey < Base
    group "Keys"
    title "Create a Tailscale auth key"
    about "Saves the new auth key in Vaultwarden for the next tailnet enrollment."
    param :item, "For", -> { Vault.choices("tailscale") }
    include KeySteps

    def new_value = { password: Tailscale.new_key }
    def see_that_it_works = conclude("The single-use Tailscale auth key expires in 24 hours.", fix(:restart_service, service: "networking/networking-tailscale"))
  end
end
