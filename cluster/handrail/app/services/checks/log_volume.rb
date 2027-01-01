module Checks
  class LogVolume < Base
    def initialize(label:, hours: 6)
      @label = label
      @hours = hours
    end

    def look
      rows = ::Loki.totals("topk(6, sum by (service) (bytes_over_time({service=~\".+\"}[#{@hours}h])))")
      info(nil, lines: rows.sort_by { |_, bytes| -bytes }.map { |labels, bytes| "#{labels['service']}: #{(bytes / 1_048_576.0).round(1)} MB in #{@hours} hours" })
    end

    def fresh = 60
  end
end
