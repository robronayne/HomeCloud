require_relative "../../lib/json_lines"

Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = false
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Traefik ends the HTTPS connection, and says so in X-Forwarded-Proto
  config.force_ssl = true
  config.ssl_options = { redirect: { exclude: ->(request) { Handrail::INTERNAL_PATHS.match?(request.path) } }, hsts: false }

  # Fluent Bit sends these lines to Loki, which keeps them in Garage. See app/services/events.rb
  config.logger = ActiveSupport::Logger.new($stdout).tap do |logger|
    logger.formatter = JsonLines.new
  end
  # request_log.rb writes one line for each instead
  config.middleware.delete Rails::Rack::Logger
  config.action_dispatch.log_rescued_responses = false
  config.log_level = ENV.fetch("LOG_LEVEL", "info")
  config.cache_store = :memory_store, { size: 8.megabytes }
  config.active_record.attributes_for_inspect = [:id]
end
