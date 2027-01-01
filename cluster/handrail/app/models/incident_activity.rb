class IncidentActivity
  # The most incidents at once in each of the last 24 hours, and the number now as the last one. Alertmanager
  # knows the number now, because the webhook can still be behind it
  def self.series(current, now: Time.current)
    prior = Database.try do
      SeenAlert.where("ends_at IS NOT NULL AND ends_at >= ?", now - 24.hours).pluck(:starts_at, :ends_at)
    end
    return unless prior

    spans = prior + current.map { |alert| [alert.starts_at, nil] }
    open = ->(at) { spans.count { |start, finish| start <= at && (finish.nil? || finish > at) } }
    hours = 24.downto(1).map do |hour|
      from = now - hour.hours
      # It only rises when one starts, so these are the only moments that can be the highest
      [from, *spans.map(&:first).select { |start| start > from && start < from + 1.hour }].map(&open).max
    end
    hours << current.size
  end
end
