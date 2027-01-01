# Writes each line of the log as JSON, with the level first. Fluent Bit sends them to Loki, and the dashboard
# "Handrail" in Grafana reads the fields. What Rails writes itself becomes the message
class JsonLines
  LONGEST = 4000

  def call(severity, _time, _program, message)
    fields = message.is_a?(Hash) ? message : { message: message.is_a?(Exception) ? message.full_message(highlight: false) : message.to_s }
    fields = fields.transform_values { |value| value.is_a?(String) ? value.scrub.strip.truncate(LONGEST) : value }
    return "" if fields[:message].blank?

    "#{{ level: severity.to_s.downcase, **fields }.to_json}\n"
  end
end
