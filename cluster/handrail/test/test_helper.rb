ENV["RAILS_ENV"] = "test"
ENV["HANDRAIL_PASSWORD"] = "a-password-for-tests"
ENV["HANDRAIL_WEBHOOK_TOKEN"] = "a-webhook-token-for-tests"
ENV["KUBERNETES_TOKEN_FILE"] = "/none"
require_relative "../config/environment"
# Not rails/test_help, which wants a database
require "active_support/testing/autorun"
require "active_support/test_case"
require "action_dispatch/testing/integration"
require "webmock/minitest"
require_relative "support/fakes"

class ActiveSupport::TestCase
  include ActiveSupport::Testing::TimeHelpers
  include Fakes

  setup do
    Clock.extra = 0
    Commands.reset!
    Rails.cache.clear
    Database.reset!
    AlertClosure.reset!
    no_alerts
    stub_request(:get, "#{url(:alertmanager)}/api/v2/silences").to_return(json([]))
    deployments_run
  end
end
