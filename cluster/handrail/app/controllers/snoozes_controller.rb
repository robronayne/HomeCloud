class SnoozesController < ApplicationController
  def create
    alert = Alertmanager.alerts.find { |row| row.fingerprint == params[:fingerprint] }
    unless alert && !alert.over? && alert.starts_at.utc.iso8601(6) == params[:occurrence]
      return redirect_to root_path, alert: "This incident has changed. No notifications were changed.", status: :see_other
    end

    snooze = NotificationSnooze.new(alert)
    if params[:resume].present?
      return head(:unprocessable_content) unless snooze.resume(params[:resume])
      Events.info("alert.resumed", "The snooze of #{alert.name} was removed", alert: alert.name, fingerprint: alert.fingerprint, by: device)
      redirect_to root_path, notice: "Snooze removed. Other matching silences may still apply.", status: :see_other
    else
      return head(:unprocessable_content) if alert.silenced || !snooze.create(params[:scope], params[:minutes])
      subject = params[:scope] == "type" ? "All #{alert.name} notifications" : "This incident’s notifications"
      Events.info("alert.snoozed", "#{subject} snoozed for #{NotificationSnooze::DURATIONS[params[:minutes]]}", alert: alert.name, fingerprint: alert.fingerprint, by: device)
      redirect_to root_path(filter: "quiet"), notice: "#{subject} snoozed for #{NotificationSnooze::DURATIONS[params[:minutes]]}.", status: :see_other
    end
  rescue Unavailable
    redirect_to root_path, alert: "Alertmanager could not confirm the change. Check the current snooze before retrying.", status: :see_other
  end
end
