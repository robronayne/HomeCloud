# The checks of one incident. They run beside each other and without the page, which asks every second
# what is there by now. So a Pi that does not answer holds up nothing but its own line
class Diagnosis
  Entry = Struct.new(:check, :result, :at, :asked, :running)
  KEEP = 30

  @all = {}
  @lock = Monitor.new

  class << self
    def for(response)
      @lock.synchronize do
        key = [response.key, response.alert&.fingerprint, response.alert&.starts_at]
        @all.delete(@all.keys.first) if @all.size >= KEEP && !@all.key?(key)
        @all[key] ||= new(response)
      end
    end

    def reset! = @lock.synchronize { @all.clear }
  end

  attr_reader :response

  def initialize(response)
    @response = response
    @lock = Monitor.new
    @entries = response.checks.transform_values { |check| Entry.new(check:) }
  end

  # Starts what is missing or too old, or from before the last command for this incident ended. The old
  # answer stays until the new one is there, but nothing is recommended because of it
  def refresh
    @lock.synchronize do
      @entries.each do |key, entry|
        next if entry.running || (entry.at && entry.at > entry.check.fresh.seconds.ago && !outdated?(entry))

        entry.running = true
        Thread.new do
          asked = Time.current
          result = Rails.application.executor.wrap { ask(key, entry) }
          @lock.synchronize { entry.result, entry.at, entry.asked, entry.running = result, Time.current, asked, false }
        end
      end
    end
    self
  end

  def results
    @lock.synchronize { @entries.transform_values do |entry|
      next Checks::Result.new(state: :loading, label: entry.check.send(:label)) unless entry.result

      outdated?(entry) && entry.result.graph.nil? ? entry.result.with(state: :loading) : entry.result
    end }
  end

  def complete? = @lock.synchronize { @entries.each_value.all?(&:result) }
  def verdict = response.verdict(results)

  private

  # A check that says the same again is not worth a line
  def ask(key, entry)
    alert = response.alert
    Events.with(alert: alert&.name, fingerprint: alert&.fingerprint, check: key.to_s) do
      started = Database.monotonic
      entry.check.result.tap do |result|
        next if entry.result && entry.result.state == result.state

        Events.write(result.state == :unknown ? :warn : :info, "check.result", "#{result.label}: #{[result.state, result.text].compact.join(', ')}",
                     state: result.state, before: entry.result&.state, seconds: Shell.seconds_since(started))
      end
    end
  end

  # Asked before the last command for this incident ended
  def outdated?(entry) = entry.asked && changed && entry.asked < changed
  def changed = Commands.recent.select { |command| command.incident == [response.alert&.fingerprint, response.alert&.starts_at] }.filter_map(&:finished_at).max
end
