module Actions
  class ReplaceAwsKey < Base
    group "Keys"
    title "Replace an AWS key"
    about "Revoke the old key in AWS after verifying the replacement."
    param :item, "Which one", -> { Vault.choices("aws") }
    param :id, "Access key ID", /\AAKIA[A-Z0-9]{16}\z/, hint: "Starts with AKIA"
    param :secret, "Secret access key", /\A[A-Za-z0-9\/+]{40}\z/, secret: true, hint: "40 characters. AWS shows it once"
    include KeySteps

    def new_value = { username: params[:id], password: secret(:secret) }

    def see_that_it_works
      conclude "Verify a backup with the new key before revoking the old key in AWS.", item[:machines] ? fix(:back_up_machine) : fix(:back_up_passwords)
    end
  end
end
