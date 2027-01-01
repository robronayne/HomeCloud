# One line for each request, instead of the five of Rails. What the page asks for every second is only there
# with LOG_LEVEL=debug, unless it fails
require "action_controller/log_subscriber"
require "action_view/log_subscriber"

Rails.application.config.after_initialize do
  next unless Rails.env.production?

  ActionController::LogSubscriber.detach_from :action_controller
  ActionView::LogSubscriber.detach_from :action_view
end

ActiveSupport::Notifications.subscribe("process_action.action_controller") do |event|
  RequestLog.write(event) if Rails.env.production? || RequestLog.on
end
