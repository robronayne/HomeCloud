# Whatever ran when the last pod stopped does not run any more
Rails.application.config.after_initialize do
  next unless Rails.env.production? && defined?(Puma)

  key = File.readable?("#{Settings[:ssh][:folder]}/key")
  Events.info("app.started", "Handrail started", node: ENV["NODE_NAME"], machines: Settings.machines.keys, ssh_key: key, tailscale: Tailscale.ready?)
  Events.warn("app.no_ssh_key", "There is no SSH key, so the checks and buttons for the machines cannot work. Run deploy_handrail.yaml", failed_at: "handrail") unless key
  Commands.forget_unfinished
end
