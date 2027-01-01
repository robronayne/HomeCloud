Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = false
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Traefik ends the HTTPS connection, and says so in X-Forwarded-Proto
  config.force_ssl = true
  config.ssl_options = { redirect: { exclude: ->(request) { Handrail::INTERNAL_PATHS.match?(request.path) } }, hsts: false }

  # Fluent Bit sends these lines to Loki, which keeps them in Garage. The word at the start is the level
  config.logger = ActiveSupport::Logger.new($stdout).tap do |logger|
    logger.formatter = ->(severity, _time, _program, message) { message.to_s.strip.empty? ? "" : "#{severity} #{message}\n" }
  end
  config.log_level = ENV.fetch("LOG_LEVEL", "info")
  config.cache_store = :memory_store, { size: 8.megabytes }
  config.active_record.attributes_for_inspect = [:id]
end
