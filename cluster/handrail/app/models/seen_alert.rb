# Every alert that Alertmanager sent, also after it is over
class SeenAlert < ApplicationRecord
  self.table_name = "alerts"

  # What Alertmanager posts to /hooks/alertmanager
  def self.record(payload)
    rows = Array(payload["alerts"]).filter_map do |alert|
      labels = alert["labels"].to_h
      next if Alertmanager::HIDDEN.include?(labels["alertname"]) || alert["fingerprint"].blank?

      { fingerprint: alert["fingerprint"], name: labels["alertname"].to_s, labels:, annotations: alert["annotations"].to_h,
        starts_at: Time.zone.parse(alert["startsAt"]),
        ends_at: (Time.zone.parse(alert["endsAt"]) if alert["status"] == "resolved") }
    end
    upsert_all(rows, unique_by: %i[fingerprint starts_at]) if rows.any?
    rows.size
  end

  def to_alert
    Alert.new(fingerprint:, name:, labels:, title: annotations["title"] || name, message: annotations["message"], starts_at:, ends_at:, silenced: false)
  end
end
