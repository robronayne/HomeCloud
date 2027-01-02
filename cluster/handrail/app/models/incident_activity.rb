class IncidentActivity
  HOURS = 24

  # How many alerts were triggered in each of the last 24 hours, the oldest hour first. Only when one started counts,
  # so nothing that happens to it later changes the chart: not its end, a snooze, or removing it from the lists
  def self.series(current, now: Time.current)
    seen = Database.try { SeenAlert.where(starts_at: (now - HOURS.hours)..now).pluck(:fingerprint, :starts_at) }
    return unless seen

    # Those that the webhook has not told about yet. It does not write the time with the same number of digits
    missing = current.map { |alert| [alert.fingerprint, alert.starts_at] }
                     .reject { |id, start| seen.any? { |other, at| other == id && (at - start).abs <= 1 } }
    hours = (seen + missing).map { |_, start| ((now - start) / 1.hour).floor }.tally
    (HOURS - 1).downto(0).map { |hour| hours.fetch(hour, 0) }
  end
end
