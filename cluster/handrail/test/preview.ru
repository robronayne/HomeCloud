# Separate Rack entry point. Never load the command, login or webhook routes.
abort "Requires the isolated test environment" unless ENV["RAILS_ENV"] == "test"
require_relative "../config/application"
Rails.application.config.session_store :cookie_store, key: "handrail_sample", same_site: :lax
Rails.application.initialize!
require_relative "preview/scenario"
require_relative "preview/service_maps"
require_relative "preview/history"

class PreviewController < PreferencesController
  skip_before_action :require_login
  layout "application"
  helper ApplicationHelper, IncidentsHelper
  helper_method :logged_in?
  prepend_view_path Rails.root.join("test/preview/views")
  protect_from_forgery with: :exception
  self.allow_forgery_protection = true
  def logged_in? = true

  before_action do
    @sample = true
    @epoch = Time.zone.at(session[:epoch] ||= Time.current.to_i)
    @scenarios = Scenario::DATA.keys.map do |id|
      quiet = sample_snoozes(id).any?
      Scenario.new(id, session[id], quiet, @epoch)
    end
    shown = @scenarios.reject { |s| session["closed_#{s.id}"] }
    @resolved = shown.select(&:finished?).map(&:alert)
    @alerts = shown.reject(&:finished?).map(&:alert)
  end

  def inbox
    @snoozes = @scenarios.to_h { |s| [s.id, sample_snoozes(s.id)] }
    @database = true
    @activity = [2, 2, 1, 0, 0, 1, 2, 1, 1, 3, 4, 3, 1, 1, 2, 2, 1, 0, 1, 1, 3, 2, 1, 0, @alerts.size]
    render "now/show"
  end

  def alert
    @scenario = @scenarios.find { |s| s.id == params[:fingerprint] }
    return head(:not_found) unless @scenario

    @alert, @results, @map = @scenario.alert, @scenario.results, @scenario.map
    @description, @finding = @scenario.description, @scenario.finding
    if request.headers["X-Poll"]
      render partial: "now/diagnostics"
    else
      render "now/alert"
    end
  end

  def snooze
    id = params[:fingerprint]
    scenario = @scenarios.find { |s| s.id == id }
    return head(:not_found) unless scenario && !scenario.started
    if params[:resume].present?
      return head(:unprocessable_content) unless sample_snoozes(id).any? { |entry| entry.id == params[:resume] }
      session.delete(params[:resume])
      return redirect_to root_path, status: :see_other, notice: "Sample snooze removed."
    end
    return head(:unprocessable_content) unless NotificationSnooze::DURATIONS.key?(params[:minutes]) && NotificationSnooze::SCOPES.include?(params[:scope])

    key = params[:scope] == "type" ? "type_#{scenario.alert.name}" : "quiet_#{id}"
    session[key] = params[:minutes].to_i.minutes.from_now.to_i
    redirect_to root_path(filter: "quiet"), status: :see_other, notice: "Sample notifications snoozed. No live alerts changed."
  end

  def close
    scenario = @scenarios.find { |s| s.id == params[:fingerprint] }
    return head(:not_found) unless scenario
    return head(:unprocessable_content) unless scenario.finished? || scenario.alert.silenced

    session["closed_#{scenario.id}"] = true
    redirect_to root_path(filter: scenario.finished? ? "closed" : "quiet"), status: :see_other, notice: "Sample alert closed."
  end

  def close_all
    @scenarios.select(&:finished?).each { |s| session["closed_#{s.id}"] = true }
    redirect_to root_path(filter: "closed"), status: :see_other, notice: "Sample alerts closed."
  end

  def sample_snoozes(id)
    { "quiet_#{id}" => "incident", "type_#{Scenario::DATA.fetch(id).first}" => "type" }.filter_map do |key, scope|
      NotificationSnooze::Entry.new(key, scope, Time.zone.at(session[key])) if session[key].to_i > Time.current.to_i
    end
  end
  private :sample_snoozes

  def simulate
    id = params[:fingerprint]
    return head(:not_found) unless Scenario::DATA.key?(id)
    scenario = @scenarios.find { |s| s.id == id }
    return head(:unprocessable_content) unless scenario.action && params[:key] == scenario.primary.to_s
    session[id] ||= Time.current.to_i
    redirect_to alert_path(id), status: :see_other
  end

  def reset
    reset_session
    redirect_to root_path, status: :see_other
  end

  def index
    @history = SampleHistory.build(@epoch)
    render "runs/index"
  end
end

Rails.application.routes.draw do
  root "preview#inbox"
  post "/", to: "preview#reset"
  get "maps", to: "preview#maps"
  get "alerts/:fingerprint", to: "preview#alert", as: :alert
  post "alerts/:fingerprint/snooze", to: "preview#snooze", as: :alert_snooze
  post "alerts/:fingerprint/close", to: "preview#close", as: :alert_closure
  post "alerts/close", to: "preview#close_all", as: :alert_closures
  post "alerts/:fingerprint", to: "preview#simulate"
  get "settings", to: "preview#show"
  post "settings", to: "preview#update"
  get "runs", to: "preview#index", as: :runs
end

# Keep framework error reports private even if the demo is on home Wi-Fi.
run lambda { |env|
  status, headers, body = Rails.application.call(env)
  if status >= 400
    body.close if body.respond_to?(:close)
    [status, { "content-type" => "text/plain" }, ["Preview request unavailable"]]
  else
    [status, headers, body]
  end
}
