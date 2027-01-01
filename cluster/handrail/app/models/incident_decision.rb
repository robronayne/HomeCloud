# A cause owns its check and the ordered list of possible fixes. Never offer a
# generic target picker or a second, conflicting fix for a downstream symptom.
class IncidentDecision
  attr_reader :verdict, :fixes, :primary, :settling

  def option = fixes[primary]

  def initialize(response, results)
    @alert = response.alert
    @fixes = {}
    return if @alert.over? || results.empty? || results.values.any? { |r| r.state == :loading }

    @verdict = response.verdict(results)
    @primary = verdict.check
    # It worked, but what measures the effect has not looked again
    @settling = own.find { |command| command.state == "done" && command.finished_at > command.action.settle.seconds.ago }
    return if settling

    suggestions = response.independent_fixes.merge(primary => verdict.try)
    candidates = response.options.select do |item|
      item.missing.all? do |param|
        param.secret || param.name == :duration ||
          (param.name == :id && %w[replace_aws_key replace_photos_key].include?(item.action.key))
      end
    end
    suggestions.each do |check, keys|
      evidence = results[check]
      next unless evidence && %i[bad waiting info].include?(evidence.state)
      next if evidence.state == :info && evidence.lines.empty? && evidence.text.blank?

      found = Array(keys).lazy.filter_map { |key| candidates.find { |item| item.action.key == key.to_s } }.select { |item| item.action.accepts?(item.params) }
      # The next one in the list once the first has worked, and the first again when there is no other
      match = found.reject { |item| done.include?(item.action) }.first || found.first
      @fixes[check] = match if match
    end
  end

  def authorize!(key, check)
    match = fixes.find { |probe, item| probe.to_s == check && key == item.action.key }
    return match.last if match

    raise Actions::Base::Invalid, "The checks no longer recommend this action. Review the current results."
  end

  # What already worked for this occurrence, and for no earlier one
  def done
    @done ||= own.select { |command| command.state == "done" }.map(&:action)
  end

  def own = Commands.recent.select { |command| command.incident == [@alert.fingerprint, @alert.starts_at] }

  # Keep evidence and presentation in sync without guessing probabilities.
  def self.ranked(probes, primary)
    probes.each_with_index.sort_by do |(key, result), index|
      [key == primary && result.state != :ok ? 0 : 1,
       %i[bad waiting unknown loading info ok].index(result.state), index]
    end.map(&:first)
  end
end
