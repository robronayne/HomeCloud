module Actions
  # What every new key goes through. A class has "new_value", with what to save
  module KeySteps
    def self.included(action)
      action.step "Save it in Vaultwarden" do
        @value = dry ? nil : new_value
        Vault.store(params[:item], **@value) unless dry
        say "Saved as #{params[:item]}. The old one is in the history of the item"
      end

      action.step "Copy it to the cluster" do
        secrets = Array(item[:secrets])
        next note("The cluster does not need it") if secrets.empty?

        secrets.each { |secret| sync_secret(secret) }
        note("#{secrets.join(' and ')} have it. What uses it restarts by itself")
      end

      action.step "Give it to the machines" do
        machines = item[:machines].to_h
        next note("No machine needs it") if machines.empty?

        input = @value&.values_at(:username, :password)&.compact&.join("\n")
        machines.each { |machine, request| on_machine(machine.to_s, request, stdin: "#{input}\n", timeout: 300) }
      end

      action.step("See that it works") { dry ? note("Not in a drill") : see_that_it_works }
    end

    def item = Vault.items.fetch(params[:item])
  end
end
