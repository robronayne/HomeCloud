module Alertmanager
  HIDDEN = %w[Watchdog].freeze # The sign of life for the VM, see "Heartbeat" in vm/README.md

  module_function

  def raw = HttpJson.get("#{Settings.url(:alertmanager)}/api/v2/alerts", name: "Alertmanager", timeout: 3)

  # with_closed: also those that were removed from the lists, and still fire
  def alerts(with_closed: false)
    rows = raw.reject { |alert| HIDDEN.include?(alert.dig("labels", "alertname")) }
    if !with_closed && rows.any? { |row| row.dig("status", "silencedBy").present? }
      closed = closures
      rows = rows.reject { |row| Array(row.dig("status", "silencedBy")).intersect?(closed) }
    end
    rows.map { |row| Alert.from_alertmanager(row) }
        .sort_by { |alert| [alert.silenced ? 1 : 0, alert.priority, -alert.starts_at.to_i] }
  end

  # From Alertmanager if it still lasts, or else from the database
  def find(fingerprint)
    return if fingerprint.blank?

    current = begin
      alerts(with_closed: true).find { |alert| alert.fingerprint == fingerprint }
    rescue Unavailable
      nil
    end
    # One that was marked as resolved is over for whoever looks at it, also while it still fires
    marked = Database.try { SeenAlert.marked.occurrence(current).first&.to_alert } if current&.silenced
    return marked if marked

    current || Database.try { SeenAlert.where(fingerprint:).order(starts_at: :desc).first&.to_alert }
  end

  # Without an answer they are shown as snoozed, which they are
  def closures
    AlertClosure.silences.keys
  rescue Unavailable
    []
  end

  def end_silence(id) = HttpJson.delete("#{Settings.url(:alertmanager)}/api/v2/silence/#{ERB::Util.url_encode(id)}", name: "Alertmanager")

  def silence(alert, duration:, comment:, labels: alert.labels)
    HttpJson.post("#{Settings.url(:alertmanager)}/api/v2/silences", {
      matchers: labels.map { |name, value| { name:, value:, isRegex: false, isEqual: true } },
      startsAt: Time.now.utc.iso8601, endsAt: duration.from_now.utc.iso8601, createdBy: "handrail", comment:
    }, name: "Alertmanager")
  end
end
