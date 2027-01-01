# Removes an alert from the lists. One that still fires stays quiet until it is over, so that only a new occurrence
# sends a message. Alertmanager cannot do that by itself: a silence ends at a time, hides the next occurrence too,
# and is lost when Alertmanager restarts. So the database remembers what was closed, and "sweep" keeps the two in step
class AlertClosure
  COMMENT = "Handrail closed this alert".freeze
  # Longer than a month, since what the monthly patching left behind can last until the next one
  LASTS = 35.days
  # A restart of Prometheus or a Pi makes alerts disappear for some minutes
  GRACE = 15.minutes

  @gone = {}
  @lock = Mutex.new

  class << self
    def create(alert)
      now = Time.current
      Alertmanager.silence(alert, duration: LASTS, comment: COMMENT)
      Database.try do
        next if SeenAlert.where(fingerprint: alert.fingerprint, ends_at: nil).update_all(closed_at: now).positive?

        # Alertmanager could not tell Handrail about it before
        SeenAlert.create!(fingerprint: alert.fingerprint, name: alert.name, labels: alert.labels, starts_at: alert.starts_at, closed_at: now,
                          annotations: { title: alert.title, message: alert.message })
      end
    end

    # One that is over. Says whether it was there
    def remove(fingerprint, starts_at)
      Database.try(0) { SeenAlert.where(fingerprint:, starts_at:, closed_at: nil).where.not(ends_at: nil).update_all(closed_at: Time.current) }.positive?
    end

    # All that were over by then. Says how many, or nil without the database
    def remove_all(time)
      Database.try { SeenAlert.where(closed_at: nil, ends_at: ..time).update_all(closed_at: Time.current) }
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

        restore(rows, silences, firing)
        finish(rows, silences, firing.map { |alert| alert["labels"] })
      ensure
        @lock.unlock
      end
    rescue Unavailable
      nil
    end

    def reset! = @gone.clear

    private

    def restore(rows, silences, firing)
      rows.each do |row|
        left = row.closed_at + LASTS - Time.current
        next if left <= 0 || silences.value?(row.labels) || firing.none? { |alert| alert["labels"] == row.labels }

        Alertmanager.silence(row.to_alert, duration: left.seconds, comment: COMMENT)
      end
    end

    def finish(rows, silences, firing)
      closed = (rows.map(&:labels) + silences.values).uniq
      @gone.keep_if { |labels, _| closed.include?(labels) && firing.exclude?(labels) }
      (closed - firing).each do |labels|
        since = @gone[labels] ||= Time.current
        next if since > GRACE.ago

        silences.each { |id, other| Alertmanager.end_silence(id) if other == labels }
        Database.try { SeenAlert.where(id: rows.select { |row| row.labels == labels }.map(&:id)).update_all(ends_at: since) }
      end
    end
  end
end
