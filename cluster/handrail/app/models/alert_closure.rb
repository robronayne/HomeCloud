# Removes an alert from the lists. One that still fires stays quiet until it is over, so that only a new occurrence
# sends a message. Alertmanager cannot do that by itself: a silence ends at a time, hides the next occurrence too,
# and is lost when Alertmanager restarts. So the database remembers what was closed, and "sweep" keeps the two in step
class AlertClosure
  COMMENT = "Handrail closed this alert".freeze
  # Longer than a month, since what the monthly patching left behind can last until the next one
  LASTS = 35.days
  # A restart of Prometheus or a Pi makes alerts disappear for some minutes
  GRACE = 15.minutes
  # How bad it is, and not which alert it is. Without these, a deploy that changes them does not bring back what was closed
  RATINGS = %w[severity priority].freeze

  @gone = {}
  @lock = Mutex.new

  class << self
    # With "resolved_by" it stays in the list under Resolved, and without it is in none
    def create(alert, resolved_by: nil)
      now = Time.current
      mark = { SeenAlert::MARK => resolved_by }.compact
      Alertmanager.silence(alert, duration: LASTS, comment: COMMENT, labels: identity(alert.labels))
      Database.try do
        open = SeenAlert.where(fingerprint: alert.fingerprint, ends_at: nil)
        # Nobody said when an earlier one ended, but it was before this one started
        open.where(starts_at: ...(alert.starts_at - 1)).update_all(ends_at: alert.starts_at, closed_at: now)
        next if open.occurrence(alert).update_all(["closed_at = ?, annotations = annotations || ?::jsonb", now, mark.to_json]).positive?

        # Alertmanager could not tell Handrail about it before
        SeenAlert.create!(fingerprint: alert.fingerprint, name: alert.name, labels: alert.labels, starts_at: alert.starts_at, closed_at: now,
                          annotations: { title: alert.title, message: alert.message, **mark })
      end
    end

    # One under Resolved. Says whether it was there
    def remove(fingerprint, starts_at)
      Database.try(0) { take_off(SeenAlert.resolved.where(fingerprint:, starts_at:)) }.positive?
    end

    # All that were under Resolved by then. Says how many, or nil without the database
    def remove_all(time)
      Database.try { take_off(SeenAlert.resolved.where("#{SeenAlert::OVER_AT} <= ?", time)) }
    end

    # The silences of what was closed: the ID of each, and the labels of its alert
    def silences
      NotificationSnooze.active.select { |row| row["createdBy"] == "handrail" && row["comment"] == COMMENT && row.dig("status", "state") == "active" }
                        .to_h { |row| [row["id"], row.fetch("matchers", []).to_h { |matcher| matcher.values_at("name", "value") }] }
    end

    # Each time that Prometheus reads the metrics
    def sweep
      return unless @lock.try_lock

      begin
        silences = self.silences
        rows = Database.try([]) { SeenAlert.where(ends_at: nil).where.not(closed_at: nil).to_a }
        return @gone.clear if silences.empty? && rows.empty?

        firing = Alertmanager.raw
        # Without its sign of life, a missing alert only means that Prometheus is away
        return unless firing.any? { |alert| Alertmanager::HIDDEN.include?(alert.dig("labels", "alertname")) }

        labels = firing.map { |alert| alert["labels"] }
        restore(rows, silences, labels)
        finish(rows, silences, labels.map { |item| identity(item) })
      ensure
        @lock.unlock
      end
    rescue Unavailable
      nil
    end

    def reset! = @gone.clear

    private

    def take_off(rows) = rows.update_all(["closed_at = COALESCE(closed_at, ?), annotations = annotations - ?", Time.current, SeenAlert::MARK])

    def identity(labels) = labels.except(*RATINGS)

    def restore(rows, silences, firing)
      # One silence is enough for an alert that is there twice, with the priority from before and the new one
      rows.sort_by(&:closed_at).reverse.uniq { |row| identity(row.labels) }.each do |row|
        same = firing.select { |labels| identity(labels) == identity(row.labels) }
        next if same.empty?

        left = row.closed_at + LASTS - Time.current
        next if left <= 0

        close_renamed(row)
        # An older silence can still name the severity and priority from before
        next if same.all? { |labels| silences.values.any? { |silence| silence <= labels } }

        Alertmanager.silence(row.to_alert, duration: left.seconds, comment: COMMENT, labels: identity(row.labels))
      end
    end

    # With another severity or priority, Alertmanager sends it as a new alert. Silenced, it would never be told that it is over
    def close_renamed(row)
      Database.try do
        ids = SeenAlert.where(name: row.name, ends_at: nil, closed_at: nil).select { |other| identity(other.labels) == identity(row.labels) }.map(&:id)
        SeenAlert.where(id: ids).update_all(closed_at: row.closed_at) if ids.any?
      end
    end

    def finish(rows, silences, firing)
      closed = (rows.map(&:labels) + silences.values).map { |labels| identity(labels) }.uniq
      @gone.keep_if { |labels, _| closed.include?(labels) && firing.exclude?(labels) }
      (closed - firing).each do |labels|
        since = @gone[labels] ||= Time.current
        next if since > GRACE.ago

        silences.each { |id, other| Alertmanager.end_silence(id) if identity(other) == labels }
        Database.try { SeenAlert.where(id: rows.select { |row| identity(row.labels) == labels }.map(&:id)).update_all(ends_at: since) }
      end
    end
  end
end
