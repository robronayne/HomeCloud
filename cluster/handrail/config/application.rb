require_relative "boot"

# Only the parts of Rails that this app uses
require "rails"
require "active_support/core_ext/integer/time"
require "active_support/core_ext/numeric/bytes"
require "active_model/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_view/railtie"
Bundler.require(*Rails.groups)
require_relative "../lib/settings"

module Handrail
  class Application < Rails::Application
    config.load_defaults 8.1
    config.time_zone = ENV.fetch("TZ_NAME", "America/Los_Angeles")

    # The login lasts a month on each device. Changing the password ends all of them
    config.session_store :cookie_store, key: "handrail", expire_after: 30.days, same_site: :lax

    # The tables are made by Ansible, from ../postgres/databases/handrail. This app never changes them
    config.active_record.migration_error = false
    config.active_record.maintain_test_schema = false
    config.generators.system_tests = nil
  end
end
