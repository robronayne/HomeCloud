class NowController < ApplicationController
  def show
    @alerts = Alertmanager.alerts
    if params[:filter] == "quiet" && @alerts.any?(&:silenced)
      begin
        active = NotificationSnooze.active
        @snoozes = @alerts.select(&:silenced).to_h { |item| [item.fingerprint, NotificationSnooze.new(item).entries(active)] }
      rescue Unavailable
        @snoozes_unavailable = true
      end
    end
  rescue Unavailable => error
    @unavailable = error.message
    @alerts = []
  ensure
    unless performed?
      @resolved, @resolved_count = Database.try([[], 0]) do
        resolved = SeenAlert.where(closed_at: nil).where.not(ends_at: nil)
        [resolved.order(ends_at: :desc).limit(20).map(&:to_alert), resolved.count]
      end
      @database = Database.up?
      @activity = IncidentActivity.series(@alerts) if @database && !@unavailable && helpers.preferences["trend"]
      render partial: "now/inbox" if request.headers["X-Poll"].present?
    end
  end

  def alert
    @alert = Alertmanager.find(params[:fingerprint])
    return not_found unless @alert

    @incident_response = Responses.for(@alert) unless @alert.over?
    if @incident_response
      @results = Diagnosis.for(@incident_response).refresh.results
      @last_action = Commands.recent.find { |item| item.incident == [@alert.fingerprint, @alert.starts_at] && item.action != Actions::SilenceAlert }
      @decision = IncidentDecision.new(@incident_response, @results)
    end
    render partial: "now/diagnostics" if request.headers["X-Poll"].present?
  end
end
