# Every alert that Alertmanager sent, also after it is over
class SeenAlert < ApplicationRecord
  self.table_name = "alerts"

  # When it left the open ones. PostgreSQL ignores a NULL here, so it is NULL only for one that is still open
  OVER_AT = "LEAST(ends_at, closed_at)".freeze
  # The annotation that says who marked it as resolved. Alertmanager may still list such an alert as firing
  MARK = "resolved_by".freeze

  scope :marked, -> { where("annotations ->> '#{MARK}' IS NOT NULL") }
  # What is under Resolved
  scope :resolved, -> { where(closed_at: nil).where.not(ends_at: nil).or(marked) }
  # Alertmanager and its webhook do not write the same time with the same number of digits
  scope :occurrence, ->(alert) { where(fingerprint: alert.fingerprint, starts_at: (alert.starts_at - 1)..(alert.starts_at + 1)) }

  # What Alertmanager posts to /hooks/alertmanager
  def self.record(payload)
    rows = Array(payload["alerts"]).filter_map do |alert|
      labels = alert["labels"].to_h
      next if Alertmanager::HIDDEN.include?(labels["alertname"]) || alert["fingerprint"].blank?

      { fingerprint: alert["fingerprint"], name: labels["alertname"].to_s, labels:, annotations: alert["annotations"].to_h,
        starts_at: Time.zone.parse(alert["startsAt"]),
        ends_at: (Time.zone.parse(alert["endsAt"]) if alert["status"] == "resolved") }
    end
    # Without losing the mark, since this also comes when Alertmanager restarted and forgot its silences
    upsert_all(rows, unique_by: %i[fingerprint starts_at], on_duplicate: Arel.sql(<<~SQL.squish)) if rows.any?
      name = EXCLUDED.name, labels = EXCLUDED.labels, ends_at = EXCLUDED.ends_at, annotations = alerts.annotations || EXCLUDED.annotations
    SQL
    rows.size
  end

  def to_alert
    Alert.new(fingerprint:, name:, labels:, title: annotations["title"] || name, message: annotations["message"], starts_at:,
              ends_at: annotations[MARK] ? closed_at : ends_at, silenced: false)
  end
end
