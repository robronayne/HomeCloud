module Actions
  class NewPassword < Base
    group "Keys"
    title "Generate a new password"
    button "Generate a new password for %{item}"
    about "Saved in Vaultwarden."
    careful "Signs out everyone who uses the old one."
    param :item, "Of which page", -> { Vault.choices("password") }
    include KeySteps

    def new_value = { password: SecureRandom.alphanumeric(28) }
    def see_that_it_works = conclude("Saved in Vaultwarden as #{params[:item]}. Verify sign-in before closing the incident.")
  end
end
