module Checks
  # Asks a Pi or the VM over SSH, for one of the things that only read. See homecloud-handrail.sh
  class Machine < Base
    include Ssh

    attr_reader :fresh

    # "bad" is a pattern that means trouble. Without it, the answer is only shown. "say" is what to show for that line
    def initialize(machine, request, label:, bad: nil, say: nil, empty: nil, limit: 40, fresh: 60, pass: nil)
      @machine = machine
      @request = request
      @label = label
      @pass = pass
      @bad = bad
      @say = say
      @empty = empty
      @limit = limit
      @fresh = fresh
    end

    def look
      return unknown("Unknown machine #{@machine}") unless @machine == "vm" || Settings.machines.key?(@machine)

      output = Shell.run(*ssh(@machine, @request), timeout: 25)
      groups = sections(output)
      lines = groups.flat_map(&:last)
      transcript = groups.map { |command, rows| ["$ #{command}", *rows].join("\n") }.join("\n\n")
      unless @bad
        return info(@empty || "No output", transcript:) if lines.empty?

        return info(nil, lines:, transcript:)
      end

      return unknown("The probe returned no output.", transcript:) if lines.empty? && %w[neighbor exporter-state].include?(@request.split.first)

      wrong = lines.grep(@bad)
      return bad(@say || wrong.last.truncate(160), lines:, transcript:) if wrong.any?

      ok(@pass || @empty || "No matching errors in the command output.", lines:, transcript:)
    rescue Shell::Failed => error
      unknown("SSH check failed on #{@machine}. #{error.message.to_s.lines.last.to_s.strip.truncate(120)}")
    end

    private

    # Remote scripts mark command boundaries with ASCII RS. Older scripts and
    # summarised requests still have an accurate SSH prompt. Never match prompts
    # against error patterns or allow them to count toward the output limit.
    def sections(output)
      groups = []
      output.each_line(chomp: true) do |line|
        if line.start_with?("\x1e")
          groups << [line.delete_prefix("\x1e").strip, []]
        elsif line.present?
          groups << ["ssh #{@machine} #{@request}", []] if groups.empty?
          groups.last.last << line.rstrip
        end
      end
      groups << ["ssh #{@machine} #{@request}", []] if groups.empty?
      groups.map { |command, rows| [command, rows.last(@limit)] }
    end
  end
end
