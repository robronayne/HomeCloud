# The X beside an alert that is snoozed or over, and the button that marks an open one as resolved
class ClosuresController < ApplicationController
  def create
    occurrence = Time.iso8601(params[:occurrence].to_s)
    return removed("closed") if AlertClosure.remove(params[:fingerprint], occurrence)

    alert = firing
    return refused("This incident has changed. Nothing was closed.") unless alert
    return refused("This incident is open. Snooze it first.") unless alert.silenced

    AlertClosure.create(alert)
    removed("quiet")
  rescue ArgumentError
    refused("This incident has changed. Nothing was closed.")
  rescue Unavailable
    refused("Alertmanager could not confirm the change. Nothing was closed.")
  end

  # For an alert that no button can repair, such as one about security. The list under Resolved is in the database
  def resolve
    alert = firing
    return refused("This incident has changed. Nothing was marked as resolved.") unless alert
    return refused("PostgreSQL is unavailable. Nothing was marked as resolved.") unless Database.up?

    AlertClosure.create(alert, resolved_by: device)
    Events.info("alert.resolved", "#{alert.name} was marked as resolved", alert: alert.name, fingerprint: alert.fingerprint, by: device)
    redirect_to root_path(filter: "closed"), notice: "Marked as resolved.", status: :see_other
  rescue Unavailable
    refused("Alertmanager could not confirm the change. Nothing was marked as resolved.")
  end

  # Everything under Resolved, up to the newest one that the page showed
  def all
    count = AlertClosure.remove_all(Time.iso8601(params[:until].to_s))
    return refused("The database could not confirm the change. Nothing was closed.") unless count

    Events.info("alert.closed", "#{count} alerts were closed", count:, by: device)
    redirect_to root_path(filter: "closed"), notice: "#{helpers.pluralize(count, 'alert')} closed.", status: :see_other
  rescue ArgumentError
    refused("The list has changed. Nothing was closed.")
  end

  private

  def firing
    Alertmanager.alerts.find { |row| row.fingerprint == params[:fingerprint] && row.starts_at.utc.iso8601(6) == params[:occurrence] }
  end

  def removed(filter)
    Events.info("alert.closed", "An alert was closed", fingerprint: params[:fingerprint], by: device)
    redirect_to(root_path(filter:), notice: "Alert closed.", status: :see_other)
  end

  def refused(reason)
    Events.warn("alert.not_closed", reason, fingerprint: params[:fingerprint], by: device)
    redirect_to(root_path, alert: reason, status: :see_other)
  end
end
