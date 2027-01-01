# The log of Handrail: what was pressed, what ran for it, and why something did not work. Each event has a name, a
# sentence, and fields to search by. See "Logs" in the README
#
#   Events.with(command: id) { Events.warn("program.failed", "Failed on worker1", machine: "worker1") }
#
# "with" adds its fields to every event inside the block, also in the methods it calls. Three of them are not fields:
#   secrets   values that must never be in the log
#   quiet     the output is not for the log
#   expected  a failure is normal here, such as while a Pi restarts
module Events
  KEY = :handrail_events
  SPECIAL = %i[secrets quiet expected].freeze
  HIDDEN = "(hidden)".freeze
  # Long enough that nothing else in the log looks like it
  OWN_SECRETS = ENV.filter_map { |name, value| value if name.match?(/PASSWORD|TOKEN|SECRET/) && !name.end_with?("_FILE") && value.length >= 8 }.freeze

  module_function

  def context = Thread.current[KEY] || {}

  def with(secrets: [], **fields)
    before = Thread.current[KEY]
    Thread.current[KEY] = context.merge(fields, secrets: Array(context[:secrets]) + secrets.compact.reject(&:empty?))
    yield
  ensure
    Thread.current[KEY] = before
  end

  %i[debug info warn error].each do |level|
    define_method(level) { |event, message, **fields| write(level, event, message, **fields) }
    module_function level
  end

  def write(level, event, message, **fields)
    fields = context.except(*SPECIAL).merge(fields).reject { |_, value| value.nil? || value == "" }
    Rails.logger.public_send(level, hide({ event:, message:, **fields }))
  end

  # A failure is an error when somebody waits for it, and a warning when a check only looked
  def failure(event, message, **fields)
    level = context[:expected] ? :debug : context[:command] ? :error : :warn
    write(level, event, message, **fields)
  end

  # An error in the code of Handrail. The lines of the app itself come first, and say where
  def crash(event, message, error, **fields)
    trace = Array(error.backtrace)
    own = trace.grep(/#{Regexp.escape(Rails.root.to_s)}/)
    error(event, "#{message}: #{error.class}: #{error.message}", failed_at: "handrail", error: error.class.name,
          trace: (own.presence || trace).first(12).map { |line| line.delete_prefix("#{Rails.root}/") }.join("\n"), **fields)
  end

  # The end says what went wrong
  def tail(text, lines: 20, most: 2000)
    text = text.to_s.scrub.gsub(/\e\[[\d;]*m/, "").delete("\x1e").lines.last(lines).join.strip
    text.size > most ? "…#{text.last(most)}" : text
  end

  def hide(value)
    case value
    when Hash then value.transform_values { |inner| hide(inner) }
    when Array then value.map { |inner| hide(inner) }
    when String, Symbol then (OWN_SECRETS + Array(context[:secrets])).reduce(value.to_s.scrub) { |text, secret| text.gsub(secret, HIDDEN) }
    else value
    end
  end
end
