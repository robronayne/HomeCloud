# Alertmanager routes this alert to both the phone and the webhook.
# Scope is derived from the current alert. Clients never send label matchers.
class NotificationSnooze
  DURATIONS = { "30" => "30 minutes", "60" => "1 hour", "240" => "4 hours", "480" => "8 hours" }.freeze
  SCOPES = %w[incident type].freeze
  Entry = Data.define(:id, :scope, :ends_at)
  COMMENT = "Handrail notification snooze"
  def initialize(alert)
    @alert = alert
  end

  def create(scope, minutes)
    return false unless SCOPES.include?(scope) && DURATIONS.key?(minutes) && @alert.name.present?

    Alertmanager.silence(@alert, duration: minutes.to_i.minutes, comment: "#{COMMENT} · #{scope}", labels: labels(scope))
    true
  end

  def self.active = HttpJson.get("#{Settings.url(:alertmanager)}/api/v2/silences", name: "Alertmanager", timeout: 3)

  def entries(rows = self.class.active)
    rows.filter_map do |row|
      next unless row["createdBy"] == "handrail" && row.dig("status", "state") == "active"
      scope = SCOPES.find { |s| row["comment"] == "#{COMMENT} · #{s}" }
      next unless scope
      matchers = row.fetch("matchers", [])
      next unless matchers.all? { |matcher| matcher["isRegex"] == false && matcher["isEqual"] != false }
      next unless matchers.to_h { |m| m.values_at("name", "value") } == labels(scope)

      Entry.new(row.fetch("id"), scope, Time.iso8601(row.fetch("endsAt")))
    end
  end

  def resume(id)
    return false if id.blank? || entries.none? { |entry| entry.id == id }

    Alertmanager.end_silence(id)
    true
  end

  private

  def labels(scope) = scope == "type" ? { "alertname" => @alert.name } : @alert.labels
end
