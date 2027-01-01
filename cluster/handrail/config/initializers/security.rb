module Handrail
  # Used from inside the cluster, over http: the health check, Prometheus and Alertmanager
  INTERNAL_PATHS = %r{\A/(up|metrics|hooks/)}
end

Rails.application.configure do
  if Rails.env.production?
    config.hosts = [Settings.public_host]
    config.host_authorization = { exclude: ->(request) { Handrail::INTERNAL_PATHS.match?(request.path) } }
  end

  config.content_security_policy do |policy|
    policy.default_src :none
    policy.script_src :self
    policy.style_src :self
    policy.img_src :self, :data
    policy.connect_src :self
    policy.manifest_src :self
    policy.form_action :self
    policy.base_uri :none
    policy.frame_ancestors :none
  end
  config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
  config.content_security_policy_nonce_directives = %w[script-src style-src]
end
